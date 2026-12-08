// macOS, from the repository root:
// xcrun swiftc app/ios/Runner/ExternalFolderImport.swift app/ios/Runner/ExternalWorkspaceCopy.swift tooling/ios/tests/ExternalFolderImportTests.swift -o /tmp/dsh-external-folder-import-tests && /tmp/dsh-external-folder-import-tests
// Uses only synthetic temporary files. Does not exercise bookmark authorization.
import Darwin
import Foundation

@main
private struct ExternalFolderImportTests {
    private typealias Importer = ExternalFolderImport
    private enum Failure: Error { case assertion(String) }

    static func main() throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: fixture) }

        let root = fixture.appendingPathComponent("root", isDirectory: true)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        let source = nested.appendingPathComponent("样本")
        let payload = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0) })
        try payload.write(to: source)
        let empty = root.appendingPathComponent("empty")
        try Data().write(to: empty)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: false)
        let outsideFile = outside.appendingPathComponent("file")
        try payload.write(to: outsideFile)
        try files.createSymbolicLink(at: root.appendingPathComponent("file-link"), withDestinationURL: outsideFile)
        try files.createSymbolicLink(at: root.appendingPathComponent("dir-link"), withDestinationURL: outside)
        let fifo = root.appendingPathComponent("pipe").path
        try check(fifo.withCString { Darwin.mkfifo($0, mode_t(0o600)) } == 0, "create FIFO")

        // Exercise the accepted limits as well as the rejection paths below.
        let dirs = Array(repeating: "d", count: 31)
        let deep = dirs.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        try files.createDirectory(at: deep, withIntermediateDirectories: true)
        let maxName = String(repeating: "a", count: 255)
        try Data().write(to: deep.appendingPathComponent(maxName))

        let limitFile = root.appendingPathComponent("limit")
        try makeSizedFile(limitFile, size: Importer.maximumBytes)
        try makeSizedFile(root.appendingPathComponent("oversize"), size: Importer.maximumBytes + 1)

        let outputURL = fixture.appendingPathComponent("output")
        let output = outputURL.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        }
        try check(output >= 0, "open caller-owned output")
        defer { _ = Darwin.close(output) }

        try check(try Importer.copy(rootURL: root, components: ["nested", "样本"], to: output) == Int64(payload.count),
                  "copy byte count across multiple chunks")
        try check(try Data(contentsOf: outputURL) == payload, "copy content")
        try check(try Data(contentsOf: source) == payload, "source content unchanged")

        try check(Darwin.ftruncate(output, 0) == 0 && Darwin.lseek(output, 0, SEEK_SET) == 0,
                  "caller still owns output")
        try check(try Importer.copy(rootURL: root, components: ["empty"], to: output) == 0, "copy empty file")
        try check(try Importer.copy(rootURL: root, components: dirs + [maxName], to: output) == 0,
                  "allow 32 components and a 255-byte name")

        for component in ["", ".", "..", "/absolute", "nested/file", "item\0suffix", String(repeating: "é", count: 128)] {
            try expect(.invalidComponents) { try Importer.copy(rootURL: root, components: [component], to: output) }
        }
        for components in [[String](), Array(repeating: "d", count: 33)] {
            try expect(.invalidComponents) { try Importer.copy(rootURL: root, components: components, to: output) }
        }
        for components in [["missing"], ["nested"], ["empty", "file"], ["pipe"], ["file-link"], ["dir-link", "file"]] {
            try expect(.unavailable) { try Importer.copy(rootURL: root, components: components, to: output) }
        }
        let symlinkRoot = URL(fileURLWithPath: root.appendingPathComponent("dir-link").path + "/", isDirectory: true)
        try expect(.unavailable) { try Importer.copy(rootURL: symlinkRoot, components: ["file"], to: output) }
        try expect(.sizeLimitExceeded) { try Importer.copy(rootURL: root, components: ["oversize"], to: output) }
        try check(try Data(contentsOf: outputURL).isEmpty, "rejected sources left output empty")

        let readOnly = outputURL.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC) }
        try check(readOnly >= 0, "open read-only output fixture")
        defer { _ = Darwin.close(readOnly) }
        try expect(.writeFailed) { try Importer.copy(rootURL: root, components: ["nested", "样本"], to: readOnly) }
        try check(try Importer.copy(rootURL: root, components: ["limit"], to: output) == Importer.maximumBytes,
                  "copy exactly 64 MiB")
        var outputInfo = stat()
        try check(Darwin.fstat(output, &outputInfo) == 0 && outputInfo.st_size == Importer.maximumBytes,
                  "output stayed open and reached the exact limit")
        // Exercise publishing and rollback in an isolated, synthetic workspace.
        let support = fixture.appendingPathComponent("Application Support", isDirectory: true)
        try files.createDirectory(at: support, withIntermediateDirectories: false)
        let working = support.appendingPathComponent("runtime/rootfs/root/workspace", isDirectory: true)
        let imports = working.appendingPathComponent("DSH-Go/ImportedExternal", isDirectory: true)
        let staging = support.appendingPathComponent("ExternalImportStaging", isDirectory: true)
        try ExternalWorkspaceCopy.cleanInterruptedImports(in: support)
        try check(!files.fileExists(atPath: staging.path), "cleanup does not create staging")
        let copied = try ExternalWorkspaceCopy.publish(in: support, name: "样本") { target in
            _ = try Importer.copy(rootURL: root, components: ["nested", "样本"], to: target)
            let pending = try files.contentsOfDirectory(atPath: staging.path)
            try check(pending.count == 1 && pending[0].hasSuffix(".partial"), "stage only outside workspace")
            try check(try Data(contentsOf: staging.appendingPathComponent(pending[0])) == payload,
                      "temporary bytes are in staging during the copy")
            for bucket in try files.contentsOfDirectory(atPath: imports.path) {
                try check(try files.contentsOfDirectory(atPath: imports.appendingPathComponent(bucket).path).isEmpty,
                          "unpublished bytes are absent from the workspace")
            }
        }
        try check(copied.hasPrefix("DSH-Go/ImportedExternal/"), "return only a relative workspace path")
        let publishedFile = working.appendingPathComponent(copied)
        try check(try Data(contentsOf: publishedFile) == payload, "published copy bytes")
        try check(try files.contentsOfDirectory(atPath: staging.path).isEmpty, "publication consumed staging file")
        let publishedFolder = publishedFile.deletingLastPathComponent()
        try check(try files.contentsOfDirectory(atPath: publishedFolder.path) == ["样本"],
                  "successful publication leaves no partial file")
        do {
            _ = try ExternalWorkspaceCopy.publish(in: support, name: "too-large") { target in
                _ = try Importer.copy(rootURL: root, components: ["oversize"], to: target)
            }
            throw Failure.assertion("oversize copy published")
        } catch Importer.CopyError.sizeLimitExceeded {}
        let originalImports = try files.contentsOfDirectory(atPath: imports.path)
        try check(originalImports.count == 1, "failed publish did not leave a second entry")
        // Simulate another writer creating the final filename during the copy.
        // Publication must fail without overwriting that writer's bytes.
        var collision: URL?
        do {
            _ = try ExternalWorkspaceCopy.publish(in: support, name: "collision") { target in
                let newImports = try files.contentsOfDirectory(atPath: imports.path)
                guard let destination = newImports.first(where: { !originalImports.contains($0) }) else {
                    throw Failure.assertion("missing destination bucket")
                }
                let existing = imports.appendingPathComponent(destination).appendingPathComponent("collision")
                try Data([9, 8]).write(to: existing)
                collision = existing
                _ = try Importer.copy(rootURL: root, components: ["nested", "样本"], to: target)
            }
            throw Failure.assertion("publication replaced a concurrent entry")
        } catch ExternalWorkspaceCopy.Failure.unavailable {}
        guard let collision else { throw Failure.assertion("missing collision fixture") }
        try check(try Data(contentsOf: collision) == Data([9, 8]), "concurrent entry was preserved")
        try check(try files.contentsOfDirectory(atPath: collision.deletingLastPathComponent().path) == ["collision"],
                  "collision cleanup removed only the staging file")
        try check(try files.contentsOfDirectory(atPath: staging.path).isEmpty,
                  "failed imports did not leave staged files")

        // Recreate a crash residue without killing the fixture process. Even a
        // workspace file with the identical basename is not a cleanup target.
        let partialName = UUID().uuidString.lowercased() + ".partial"
        let partial = staging.appendingPathComponent(partialName)
        let workspacePartial = publishedFolder.appendingPathComponent(partialName)
        try Data([4, 5]).write(to: workspacePartial)
        try makeSizedFile(partial, size: 123)
        let unexpected = staging.appendingPathComponent("unrecognized")
        try Data([6, 7]).write(to: unexpected)
        try expectWorkspaceUnavailable { try ExternalWorkspaceCopy.cleanInterruptedImports(in: support) }
        try check(files.fileExists(atPath: partial.path), "invalid layout leaves recognized artifacts alone")
        try check(try Data(contentsOf: unexpected) == Data([6, 7]), "unexpected data was not deleted")
        try files.removeItem(at: unexpected)

        let stagedLink = staging.appendingPathComponent(UUID().uuidString.lowercased() + ".partial")
        try files.createSymbolicLink(at: stagedLink, withDestinationURL: source)
        try expectWorkspaceUnavailable { try ExternalWorkspaceCopy.cleanInterruptedImports(in: support) }
        try check(try files.destinationOfSymbolicLink(atPath: stagedLink.path) == source.path,
                  "cleanup refused the symlink even with a controlled name")
        try files.removeItem(at: stagedLink)
        try ExternalWorkspaceCopy.cleanInterruptedImports(in: support)
        try ExternalWorkspaceCopy.cleanInterruptedImports(in: support)
        try check(try files.contentsOfDirectory(atPath: staging.path).isEmpty, "interrupted copy cleaned")
        try check(try Data(contentsOf: source) == payload, "cleanup preserved original bytes")
        try check(try Data(contentsOf: publishedFile) == payload, "cleanup preserved ready copy bytes")
        try check(try Data(contentsOf: collision) == Data([9, 8]), "cleanup preserved colliding workspace file")
        try check(try Data(contentsOf: workspacePartial) == Data([4, 5]), "cleanup never scans the workspace")

        try files.removeItem(at: staging)
        try files.createSymbolicLink(at: staging, withDestinationURL: outside)
        try expectWorkspaceUnavailable { try ExternalWorkspaceCopy.cleanInterruptedImports(in: support) }
        try expectWorkspaceUnavailable {
            _ = try ExternalWorkspaceCopy.publish(in: support, name: "redirect") { _ in
                throw Failure.assertion("followed staging directory symlink")
            }
        }
        try check(try Data(contentsOf: outsideFile) == payload, "staging directory symlink target was untouched")
        print("ExternalFolderImport tests passed")
    }

    private static func makeSizedFile(_ url: URL, size: Int64) throws {
        let fd = url.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600)) }
        try check(fd >= 0, "open sparse fixture")
        defer { _ = Darwin.close(fd) }
        try check(Darwin.ftruncate(fd, size) == 0, "size sparse fixture")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure.assertion(message) }
    }

    private static func expectWorkspaceUnavailable(_ run: () throws -> Void) throws {
        do {
            try run()
        } catch ExternalWorkspaceCopy.Failure.unavailable {
            return
        }
        throw Failure.assertion("expected workspace copy to be unavailable")
    }

    private static func expect(_ expected: Importer.CopyError, _ run: () throws -> Int64) throws {
        do {
            _ = try run()
        } catch let error as Importer.CopyError where error == expected {
            return
        }
        throw Failure.assertion("expected \(expected)")
    }
}
