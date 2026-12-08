import Foundation

/// Persisted settings for one explicitly picked external folder, not a grant.
struct ExternalFolderMountPolicy: Codable, Equatable, Sendable {
    static let maxEntries = 10

    enum ValidationError: Error, Equatable {
        case invalidAlias
        case duplicateAlias(String)
        case tooManyEntries
    }

    let alias: String
    let writable: Bool
    var guestPath: String { "/mnt/external/\(alias)" }

    init(alias: String, writable: Bool = false) throws {
        self.alias = try Self.normalizeAlias(alias)
        self.writable = writable
    }

    static func normalizeAlias(_ raw: String) throws -> String {
        let alias = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let bytes = alias.utf8
        let alphanumeric: (UInt8) -> Bool = { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        guard bytes.count <= 64, let first = bytes.first, alphanumeric(first),
            bytes.dropFirst().allSatisfy({ alphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 })
        else { throw ValidationError.invalidAlias }
        return alias
    }

    static func validate(_ mounts: [Self]) throws {
        guard mounts.count <= maxEntries else { throw ValidationError.tooManyEntries }
        var seen = Set<String>()
        for mount in mounts where !seen.insert(mount.alias.lowercased()).inserted {
            throw ValidationError.duplicateAlias(mount.alias)
        }
    }

    private enum CodingKeys: String, CodingKey { case alias, writable }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(alias: data.decode(String.self, forKey: .alias),
                      writable: data.decodeIfPresent(Bool.self, forKey: .writable) ?? false)
    }
}
