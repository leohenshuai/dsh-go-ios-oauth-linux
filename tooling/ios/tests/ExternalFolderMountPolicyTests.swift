import Foundation

@main
struct ExternalFolderMountPolicyTests {
    static func main() throws {
        typealias Policy = ExternalFolderMountPolicy
        let readOnly = try Policy(alias: " My-project_1.0 ")
        precondition(readOnly.guestPath == "/mnt/external/My-project_1.0")
        precondition(!readOnly.writable)
        for alias in ["", ".", "..", ".hidden", "a/../b", "x\\y", "资料", "a\n", "a\0", String(repeating: "a", count: 65)] {
            do {
                _ = try Policy(alias: alias)
                preconditionFailure("Invalid alias was accepted")
            } catch Policy.ValidationError.invalidAlias {}
        }
        let duplicate = try Policy(alias: "my-project_1.0", writable: true)
        do {
            try Policy.validate([readOnly, duplicate])
            preconditionFailure("Duplicate alias was accepted")
        } catch Policy.ValidationError.duplicateAlias(_) {}
        let many = try (0...Policy.maxEntries).map { try Policy(alias: "folder-\($0)") }
        do {
            try Policy.validate(many)
            preconditionFailure("Mount count limit was not enforced")
        } catch Policy.ValidationError.tooManyEntries {}
        let decoder = JSONDecoder()
        let safe = try decoder.decode(Policy.self, from: Data(#"{"alias":"docs"}"#.utf8))
        precondition(!safe.writable)
        let encoded = try JSONEncoder().encode(duplicate)
        let decoded = try decoder.decode(Policy.self, from: encoded)
        precondition(decoded == duplicate && decoded.writable)
        print("External folder mount policy tests passed")
    }
}
