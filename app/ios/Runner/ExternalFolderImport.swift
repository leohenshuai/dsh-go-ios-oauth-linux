import Darwin
import Foundation

/// An explicit, one-file native copy, not a live mount.
enum ExternalFolderImport {
    static let maximumComponents = 32
    static let maximumBytes: Int64 = 64 * 1_024 * 1_024

    enum CopyError: LocalizedError, Equatable {
        case invalidComponents
        case unavailable
        case sizeLimitExceeded
        case sourceChanged
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .invalidComponents: return "Invalid external file location."
            case .unavailable: return "The external file could not be read."
            case .sizeLimitExceeded: return "The external file exceeds the 64 MiB import limit."
            case .sourceChanged: return "The external file changed during import."
            case .writeFailed: return "The imported copy could not be written."
            }
        }
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private static let sourceFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    private static let chunkBytes = 64 * 1_024

    /// Call synchronously on a native worker, only in response to a native user
    /// action and inside `ExternalFolderBookmarks.withFolderAccess` with the
    /// engine and guest exclusion gate held. This does not acquire a scope or gate.
    /// `output` is a fresh, native-owned temporary regular file open for writing
    /// at offset zero. The caller keeps ownership and must discard it on any error;
    /// it can contain partial bytes. Publish it only after a successful copy and
    /// successful caller-side finalization. No source handles escape this call.
    static func copy(rootURL: URL, components: [String], to output: Int32) throws -> Int64 {
        guard let leaf = components.last, components.count <= maximumComponents,
              components.allSatisfy(isValidComponent) else { throw CopyError.invalidComponents }
        guard rootURL.isFileURL else { throw CopyError.unavailable }
        let path = rootURL.path
        guard path.utf8.first == 0x2f, !path.utf8.contains(0) else { throw CopyError.unavailable }
        // A trailing slash can defeat O_NOFOLLOW on the final component. Use
        // the original scoped root without standardizing or resolving it again.
        var rootBytes = path.utf8[...]
        while rootBytes.last == 0x2f { rootBytes = rootBytes.dropLast() }
        guard !rootBytes.isEmpty else { throw CopyError.unavailable }
        let rootPath = String(decoding: rootBytes, as: UTF8.self)
        var parent = rootPath.withCString { Darwin.open($0, directoryFlags) }
        guard parent >= 0 else { throw CopyError.unavailable }
        defer { _ = Darwin.close(parent) }

        for component in components.dropLast() {
            let child = component.withCString { Darwin.openat(parent, $0, directoryFlags) }
            guard child >= 0 else { throw CopyError.unavailable }
            _ = Darwin.close(parent)
            parent = child
        }

        // Skip known special files without opening them. The precheck is not
        // authoritative: the path can change, so verify the opened fd as well.
        var entry = stat()
        let found = leaf.withCString { Darwin.fstatat(parent, $0, &entry, AT_SYMLINK_NOFOLLOW) }
        guard found == 0, isRegular(entry) else { throw CopyError.unavailable }
        let source = leaf.withCString { Darwin.openat(parent, $0, sourceFlags) }
        guard source >= 0 else { throw CopyError.unavailable }
        defer { _ = Darwin.close(source) }
        var initial = stat()
        guard Darwin.fstat(source, &initial) == 0, isRegular(initial) else { throw CopyError.unavailable }
        guard initial.st_dev == entry.st_dev, initial.st_ino == entry.st_ino else { throw CopyError.sourceChanged }
        guard initial.st_size >= 0 else { throw CopyError.unavailable }
        guard initial.st_size <= maximumBytes else { throw CopyError.sizeLimitExceeded }

        var buffer = [UInt8](repeating: 0, count: chunkBytes)
        var copied: Int64 = 0
        while copied < initial.st_size {
            let requested = Int(min(Int64(chunkBytes), initial.st_size - copied))
            let count = try buffer.withUnsafeMutableBytes { bytes in
                try read(source, into: bytes, count: requested)
            }
            guard count > 0 else { throw CopyError.sourceChanged } // Early EOF.
            try buffer.withUnsafeBytes { bytes in
                try write(output, from: bytes, count: count)
            }
            copied += Int64(count)
        }
        // Detect growth without writing any byte past the initial size or cap.
        let extra = try buffer.withUnsafeMutableBytes { bytes in
            try read(source, into: bytes, count: 1)
        }
        guard extra == 0 else { throw CopyError.sourceChanged }

        var final = stat()
        guard Darwin.fstat(source, &final) == 0 else { throw CopyError.unavailable }
        // Metadata checks catch observable changes, not a filesystem snapshot.
        // Don't compare atime, which our own reads may update.
        guard isRegular(final), final.st_size == initial.st_size,
              sameTime(final.st_mtimespec, initial.st_mtimespec),
              sameTime(final.st_ctimespec, initial.st_ctimespec) else { throw CopyError.sourceChanged }
        return copied
    }

    private static func isValidComponent(_ component: String) -> Bool {
        // Swift String vends valid UTF-8; limit and reject separators by byte.
        let bytes = component.utf8
        return !bytes.isEmpty && bytes.count <= 255 && component != "." && component != ".."
            && !bytes.contains(0x2f) && !bytes.contains(0)
    }

    private static func isRegular(_ info: stat) -> Bool {
        (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }

    private static func sameTime(_ lhs: timespec, _ rhs: timespec) -> Bool {
        lhs.tv_sec == rhs.tv_sec && lhs.tv_nsec == rhs.tv_nsec
    }

    private static func read(_ fd: Int32, into buffer: UnsafeMutableRawBufferPointer, count: Int) throws -> Int {
        while true {
            let result = Darwin.read(fd, buffer.baseAddress, count)
            if result >= 0 { return result }
            if errno != EINTR { throw CopyError.unavailable }
        }
    }

    private static func write(_ fd: Int32, from buffer: UnsafeRawBufferPointer, count: Int) throws {
        // The caller only supplies nonempty chunks from the allocated buffer.
        let address = buffer.baseAddress!
        var written = 0
        while written < count {
            let result = Darwin.write(fd, address.advanced(by: written), count - written)
            if result > 0 {
                written += result
            } else if result == 0 || errno != EINTR {
                throw CopyError.writeFailed
            }
        }
    }
}
