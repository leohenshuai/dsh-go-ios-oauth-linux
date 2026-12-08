import Darwin
import Foundation

/// Read-only, one-directory-at-a-time browse for the native external-folder UI.
enum ExternalFolderContents {
    static let maximumComponents = 32
    static let maximumEntriesScanned = 4_096

    struct Entry: Equatable, Sendable {
        let name: String
        let isDirectory: Bool
        let bytes: Int64?
    }

    enum ListError: LocalizedError, Equatable {
        case invalidComponents
        case unavailable
        case scanLimitExceeded

        var errorDescription: String? {
            switch self {
            case .invalidComponents: return "Invalid external folder location."
            case .unavailable: return "The external folder could not be read."
            case .scanLimitExceeded: return "The external folder contains too many entries to browse."
            }
        }
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// Production callers must use the original scoped root URL synchronously inside
    /// `ExternalFolderBookmarks.withFolderAccess`, on a native worker with the
    /// engine and guest exclusion gate held. This does not acquire a scope or gate;
    /// only the decoded entry metadata escapes the call. `[]` lists the root.
    static func list(rootURL: URL, components: [String]) throws -> [Entry] {
        guard components.count <= maximumComponents,
              components.allSatisfy(isValidComponent) else {
            throw ListError.invalidComponents
        }
        guard rootURL.isFileURL else { throw ListError.unavailable }
        let path = rootURL.path
        guard path.utf8.first == 0x2f, !path.utf8.contains(0) else {
            throw ListError.unavailable
        }
        // A trailing slash can defeat O_NOFOLLOW on the final component. Never
        // standardize the trusted bookmark path or resolve it again here.
        var rootBytes = path.utf8[...]
        while rootBytes.last == 0x2f { rootBytes = rootBytes.dropLast() }
        guard !rootBytes.isEmpty else { throw ListError.unavailable }
        let rootPath = String(decoding: rootBytes, as: UTF8.self)
        var fd = rootPath.withCString { Darwin.open($0, directoryFlags) }
        guard fd >= 0 else { throw ListError.unavailable }
        defer { if fd >= 0 { _ = Darwin.close(fd) } }

        // Resolve one relative component against the already-open parent. No
        // user-supplied component is ever appended to the absolute root path.
        for component in components {
            let child = component.withCString { Darwin.openat(fd, $0, directoryFlags) }
            guard child >= 0 else { throw ListError.unavailable }
            _ = Darwin.close(fd)
            fd = child
        }

        guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name),
              let directory = Darwin.fdopendir(fd) else { throw ListError.unavailable }
        let directoryFD = fd
        fd = -1 // The stream now owns the descriptor.
        defer { _ = Darwin.closedir(directory) }

        var scanned = 0
        var entries: [Entry] = []
        while true {
            errno = 0
            guard let item = Darwin.readdir(directory) else {
                guard errno == 0 else { throw ListError.unavailable }
                break
            }
            // Count all raw records, not just visible files. At the limit only
            // probe for EOF; never stat the extra record or return a partial list.
            guard scanned < maximumEntriesScanned else { throw ListError.scanLimitExceeded }
            scanned += 1
            if let entry = try readEntry(item, nameOffset: nameOffset, directoryFD: directoryFD) {
                entries.append(entry)
            }
        }
        return entries
    }

    private static func isValidComponent(_ component: String) -> Bool {
        let bytes = component.utf8
        return !bytes.isEmpty && bytes.count <= 255 && component != "." && component != ".."
            && !bytes.contains(0x2f) && !bytes.contains(0)
    }

    private static func readEntry(
        _ item: UnsafeMutablePointer<dirent>, nameOffset: Int, directoryFD: Int32
    ) throws -> Entry? {
        let length = Int(item.pointee.d_namlen)
        // readdir may return packed records shorter than MemoryLayout<dirent>.size.
        // Access only the bytes in this record, never copy the full d_name tuple.
        guard length > 0, length <= 255,
              nameOffset + length < Int(item.pointee.d_reclen) else { return nil }
        let namePointer = UnsafeRawPointer(item).advanced(by: nameOffset)
        let address = namePointer.assumingMemoryBound(to: CChar.self)
        guard address[length] == 0,
              let name = String(bytes: UnsafeRawBufferPointer(start: namePointer, count: length),
                                encoding: .utf8),
              isValidComponent(name) else { return nil }

        var info = stat()
        guard Darwin.fstatat(directoryFD, address, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            // A provider or the user may remove the entry during enumeration.
            if errno == ENOENT { return nil }
            throw ListError.unavailable
        }
        switch info.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR): return Entry(name: name, isDirectory: true, bytes: nil)
        case mode_t(S_IFREG): return Entry(name: name, isDirectory: false, bytes: info.st_size)
        default: return nil // Including symbolic links, regardless of target type.
        }
    }
}
