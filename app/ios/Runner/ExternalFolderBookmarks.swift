import Darwin
import Foundation

/// App-native registry for picker-authorized folders. It does not mount, copy,
/// or enumerate them. Only an explicit native lease holds a live scope.
///
/// Use one instance per store in this process, with no other writers. The lock
/// protects metadata and short local store transactions; provider calls and the
/// access closure run outside the lock. Run provider operations on a native
/// worker: even bookmark resolution or a directory check can block on a provider.
final class ExternalFolderBookmarks: @unchecked Sendable {
    static let shared = Result { try ExternalFolderBookmarks() }
    static let maximumCount = 10

    struct Metadata: Equatable, Identifiable, Sendable {
        let id: UUID
        let displayName: String
        let mount: ExternalFolderMountPolicy?
    }

    // Registry-generated errors do not expose paths or raw Foundation errors.
    enum RegistryError: Error, Equatable {
        case invalidDisplayName
        case invalidFolderURL
        case notDirectory
        case symbolicLinkRoot
        case limitReached
        case busy
        case notRegistered                 // Unknown or removed UUID.
        case scopeDenied                   // No usable security scope (e.g. revoked permission).
        case bookmarkCreationFailed
        case staleBookmark                 // User must pick the folder again.
        case bookmarkUnavailable           // Could not resolve (e.g. removed folder or unavailable provider).
        case folderUnavailable             // Resolved, but could not inspect the root.
        case storageUnavailable
        case invalidStore
    }

    private struct Record: Codable {
        let id: UUID
        let displayName: String
        let bookmark: Data
        let mount: ExternalFolderMountPolicy?

        var metadata: Metadata { Metadata(id: id, displayName: displayName, mount: mount) }
    }

    private let storageURL: URL
    private let lock = NSLock()
    private var records: [Record]
    // Reserved before any picker/resolve I/O, cleared on every exit after the
    // acquired scope (if any) is closed. Mutations fail busy during this window.
    private var operationInProgress = false

    /// The default is private Application Support, outside the runtime tree,
    /// Documents and App Groups. Inject only an app-controlled file URL for tests.
    /// Fixtures can seed a property-list array of dictionaries with `id` (UUID
    /// string), `displayName` (string) and `bookmark` (nonempty synthetic Data).
    /// Listing/removing fixture entries does not resolve their bookmarks.
    init(storageURL: URL? = nil) throws {
        let fileManager = FileManager.default
        let file: URL
        do {
            if let storageURL = storageURL {
                guard storageURL.isFileURL else { throw RegistryError.storageUnavailable }
                file = storageURL
                try fileManager.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
            } else {
                let support = try fileManager.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask,
                                                  appropriateFor: nil,
                                                  create: true)
                var directory = support.appendingPathComponent("ExternalFolderBookmarks", isDirectory: true)
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                file = directory.appendingPathComponent("registry.plist", isDirectory: false)
            }
        } catch {
            throw RegistryError.storageUnavailable
        }
        self.storageURL = file
        records = try Self.load(from: file)
    }

    /// Returns only IDs and display labels; does not check the provider or imply access.
    func list() -> [Metadata] {
        locked { records.map { $0.metadata } }
    }

    /// Trusted native callers must pass the original URL returned by a user-driven
    /// `UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)`.
    /// URL/scope checks cannot prove picker provenance: never accept constructed
    /// URLs or any path supplied by the runtime. Hold the native exclusion gate
    /// described in `withFolderAccess(id:_:)` for this operation too.
    @discardableResult
    func add(pickedFolderURL: URL, displayName: String) throws -> Metadata {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeDisplayName(name) else { throw RegistryError.invalidDisplayName }
        guard pickedFolderURL.isFileURL else { throw RegistryError.invalidFolderURL }
        try locked {
            guard !operationInProgress else { throw RegistryError.busy }
            guard records.count < Self.maximumCount else { throw RegistryError.limitReached }
            operationInProgress = true
        }
        defer { locked { operationInProgress = false } }

        let bookmark = try Self.withValidatedScope(at: pickedFolderURL) {
            do {
                // iOS document-picker bookmarks use ordinary creation options;
                // `.withSecurityScope` is a macOS-only option.
                return try pickedFolderURL.bookmarkData(options: [],
                                                        includingResourceValuesForKeys: nil,
                                                        relativeTo: nil)
            } catch {
                throw RegistryError.bookmarkCreationFailed
            }
        }
        guard !bookmark.isEmpty else { throw RegistryError.bookmarkCreationFailed }
        let record = Record(id: UUID(), displayName: name, bookmark: bookmark, mount: nil)
        try locked { try save(records + [record]) }
        return record.metadata
    }

    /// Configure live access for an existing picker grant. A nil policy keeps
    /// the bookmark available to the native browser without exposing it to iSH.
    func configureMount(id: UUID, policy: ExternalFolderMountPolicy?) throws {
        try locked {
            guard !operationInProgress else { throw RegistryError.busy }
            guard let index = records.firstIndex(where: { $0.id == id }) else {
                throw RegistryError.notRegistered
            }
            let original = records[index]
            var updated = records
            updated[index] = Record(id: original.id, displayName: original.displayName,
                                    bookmark: original.bookmark, mount: policy)
            try ExternalFolderMountPolicy.validate(updated.compactMap { $0.mount })
            try save(updated)
        }
    }

    /// Revokes this registry's future access via the UUID by forgetting the bookmark.
    /// Does not delete or modify the external folder or revoke independent OS grants.
    func remove(id: UUID) throws {
        try locked {
            guard !operationInProgress else { throw RegistryError.busy }
            guard let index = records.firstIndex(where: { $0.id == id }) else {
                throw RegistryError.notRegistered
            }
            var updated = records
            updated.remove(at: index)
            try save(updated)
        }
    }

    /// Native-only synchronous access to the live folder. The caller MUST already
    /// hold a native exclusion gate that excludes same-process runtime/guest work
    /// from before resolution until this method returns and the scope is closed.
    /// This registry's lock is not that gate. A short scope gives no same-process
    /// isolation. Do not retain/export the URL, derived paths or open handles,
    /// dispatch work, reenter scoped access, or wait for other work in `body`.
    /// Body errors propagate to the native caller; sanitize them before bridging.
    /// Coordinate provider I/O as appropriate. Root validation is point-in-time;
    /// the caller must handle path races and enforce child-path containment.
    func withFolderAccess(id: UUID, _ body: (URL) throws -> Void) throws {
        let bookmark = try locked {
            guard !operationInProgress else { throw RegistryError.busy }
            guard let record = records.first(where: { $0.id == id }) else {
                throw RegistryError.notRegistered
            }
            operationInProgress = true
            return record.bookmark
        }
        defer { locked { operationInProgress = false } }

        let url = try Self.resolve(bookmark)
        try Self.withValidatedScope(at: url) { try body(url) }
    }

    /// Native lease for a single iSH job. The embedding owner must hold these
    /// objects through job cleanup, including descriptor unmounting. Do not
    /// expose the URL, bookmark, or descriptor to JS or to the guest.
    final class MountLease {
        let policy: ExternalFolderMountPolicy
        let descriptor: Int32
        private let url: URL

        fileprivate init(policy: ExternalFolderMountPolicy, descriptor: Int32, url: URL) {
            self.policy = policy
            self.descriptor = descriptor
            self.url = url
        }

        deinit {
            _ = Darwin.close(descriptor)
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// The embedding owner must serialize this call with live mount mutation
    /// and revoke; the file scope is App-wide while a lease exists.
    func openConfiguredMounts() throws -> [MountLease] {
        let configured = try locked {
            guard !operationInProgress else { throw RegistryError.busy }
            operationInProgress = true
            return records.filter { $0.mount != nil }
        }
        defer { locked { operationInProgress = false } }
        return try configured.map { record in
            guard let policy = record.mount else { throw RegistryError.invalidStore }
            let url = try Self.resolve(record.bookmark)
            let path = try Self.scopePath(url)
            guard url.startAccessingSecurityScopedResource() else { throw RegistryError.scopeDenied }
            let descriptor = path.withCString {
                Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else {
                url.stopAccessingSecurityScopedResource()
                throw RegistryError.folderUnavailable
            }
            return MountLease(policy: policy, descriptor: descriptor, url: url)
        }
    }

    private static func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark,
                          options: .withoutUI,
                          relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw RegistryError.scopeDenied
        } catch {
            throw RegistryError.bookmarkUnavailable
        }
        guard !stale else { throw RegistryError.staleBookmark }
        return url
    }

    private static func scopePath(_ url: URL) throws -> String {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
            throw RegistryError.invalidFolderURL
        }
        // A trailing slash can defeat a final-component NOFOLLOW check.
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard path != "/" else { throw RegistryError.invalidFolderURL }
        return path
    }

    private static func withValidatedScope<T>(at url: URL, _ body: () throws -> T) throws -> T {
        let path = try scopePath(url)
        guard url.startAccessingSecurityScopedResource() else { throw RegistryError.scopeDenied }
        defer { url.stopAccessingSecurityScopedResource() }

        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            throw (code == EACCES || code == EPERM)
                ? RegistryError.scopeDenied : RegistryError.folderUnavailable
        }
        let kind = info.st_mode & mode_t(S_IFMT)
        guard kind != mode_t(S_IFLNK) else { throw RegistryError.symbolicLinkRoot }
        guard kind == mode_t(S_IFDIR) else { throw RegistryError.notDirectory }
        return try body()
    }

    private static func isSafeDisplayName(_ name: String) -> Bool {
        // Display-only labels, not path components or unique mount names. Admit
        // international letters/marks/numbers and limited ASCII separators.
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 128,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters)
            .union(CharacterSet(charactersIn: " -_."))
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func load(from file: URL) throws -> [Record] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw RegistryError.storageUnavailable
        }
        guard let decoded = try? PropertyListDecoder().decode([Record].self, from: data),
              decoded.count <= maximumCount,
              Set(decoded.map { $0.id }).count == decoded.count,
              decoded.allSatisfy({ isSafeDisplayName($0.displayName) && !$0.bookmark.isEmpty }) else {
            throw RegistryError.invalidStore
        }
        do {
            try ExternalFolderMountPolicy.validate(decoded.compactMap { $0.mount })
        } catch {
            throw RegistryError.invalidStore
        }
        return decoded
    }

    /// Call only while holding `lock`; in-memory state changes after atomic store
    /// replacement succeeds. Complete protection can make the file unavailable
    /// while locked; surface the error rather than falling back to weaker storage.
    private func save(_ updated: [Record]) throws {
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(updated)
            try data.write(to: storageURL, options: [.atomic, .completeFileProtection])
        } catch {
            throw RegistryError.storageUnavailable
        }
        records = updated
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
