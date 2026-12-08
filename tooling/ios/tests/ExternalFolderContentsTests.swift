// macOS: from the repository root, run
// xcrun swiftc app/ios/Runner/ExternalFolderContents.swift tooling/ios/tests/ExternalFolderContentsTests.swift -o /tmp/dsh-external-folder-tests && /tmp/dsh-external-folder-tests
// Exercises the descriptor walk in an owned temporary directory, not bookmark authorization.
import Darwin
import Foundation

@main
private struct ExternalFolderContentsTests {
    private enum Failure: Error { case assertion(String) }
    private typealias Contents = ExternalFolderContents

    static func main() throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: fixture) }

        let root = fixture.appendingPathComponent("root", isDirectory: true)
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        try files.createDirectory(at: sub, withIntermediateDirectories: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: false)
        let payload = Data([1, 2, 3])
        try payload.write(to: root.appendingPathComponent("item"))
        try payload.write(to: sub.appendingPathComponent("nested"))
        try payload.write(to: outside.appendingPathComponent("secret"))
        try files.createSymbolicLink(at: root.appendingPathComponent("file-link"),
                                     withDestinationURL: outside.appendingPathComponent("secret"))
        try files.createSymbolicLink(at: root.appendingPathComponent("dir-link"), withDestinationURL: outside)
        let fifo = root.appendingPathComponent("pipe").path
        try check(fifo.withCString { mkfifo($0, mode_t(0o600)) } == 0, "create special-file fixture")

        let rows = try Contents.list(rootURL: root, components: []).sorted { $0.name < $1.name }
        try check(rows == [.init(name: "item", isDirectory: false, bytes: 3),
                           .init(name: "sub", isDirectory: true, bytes: nil)], "regular files and directories only")
        try check(try Contents.list(rootURL: root, components: ["sub"]) == [
            .init(name: "nested", isDirectory: false, bytes: 3)
        ], "list child descriptor")

        for component in ["", ".", "..", "/absolute", "sub/nested", "sub\0suffix", String(repeating: "é", count: 128)] {
            try expect(.invalidComponents) { try Contents.list(rootURL: root, components: [component]) }
        }
        try expect(.invalidComponents) {
            try Contents.list(rootURL: root, components: Array(repeating: "sub", count: 33))
        }
        for component in ["dir-link", "file-link", "item", "pipe", "missing"] {
            try expect(.unavailable) { try Contents.list(rootURL: root, components: [component]) }
        }
        let linkWithSlash = URL(fileURLWithPath: root.appendingPathComponent("dir-link").path + "/", isDirectory: true)
        try expect(.unavailable) { try Contents.list(rootURL: linkWithSlash, components: []) }

        let many = fixture.appendingPathComponent("many", isDirectory: true)
        try files.createDirectory(at: many, withIntermediateDirectories: false)
        // Symlinks are filtered from the response but still count toward the scan budget.
        for i in 0...Contents.maximumEntriesScanned {
            try files.createSymbolicLink(at: many.appendingPathComponent("link-\(i)"), withDestinationURL: outside)
        }
        try expect(.scanLimitExceeded) { try Contents.list(rootURL: many, components: []) }
        print("ExternalFolderContents tests passed")
    }

    private static func check(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure.assertion(description) }
    }

    private static func expect(_ expected: Contents.ListError, _ run: () throws -> [Contents.Entry]) throws {
        do {
            _ = try run()
        } catch let error as Contents.ListError where error == expected {
            return
        }
        throw Failure.assertion("expected \(expected)")
    }
}
