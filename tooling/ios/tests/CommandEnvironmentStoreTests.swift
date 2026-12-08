// macOS (does not open Keychain): from the repository root, run
// xcrun swiftc app/ios/Runner/CommandEnvironmentStore.swift tooling/ios/tests/CommandEnvironmentStoreTests.swift -o /tmp/dsh-command-env-tests && /tmp/dsh-command-env-tests
import Foundation

private final class MemoryStorage: CommandEnvironmentStore.Storage {
  var data: Data?
  var writeCount = 0

  func read() throws -> Data? { data }

  func write(_ data: Data) throws {
    self.data = data
    writeCount += 1
  }
}

@main
private struct CommandEnvironmentStoreTests {
  private enum TestFailure: Error {
    case assertion(String)
  }

  static func main() throws {
    let storage = MemoryStorage()
    let store = CommandEnvironmentStore(storage: storage)
    try check(store.list().isEmpty, "new store is empty")
    try check(store.reveal(name: "MISSING") == nil, "missing reveal returns nil")
    try expect(.missingValue) { try store.save(name: "MISSING", value: nil, enabled: true) }
    try store.delete(name: "MISSING")
    try check(storage.writeCount == 0, "missing operations do not write")

    try store.save(name: "Z_EXAMPLE", value: "dummy-newline\n🙂", enabled: false)
    try store.save(name: "A_0", value: "", enabled: true)
    try check(store.list() == [.init(name: "A_0", enabled: true), .init(name: "Z_EXAMPLE", enabled: false)],
      "list is sorted and provides metadata only")
    try check(store.reveal(name: "Z_EXAMPLE") == "dummy-newline\n🙂", "disabled value can be revealed explicitly")
    try check(store.enabledSnapshot() == ["A_0": ""], "disabled entry is absent from injection")
    try store.save(name: "Z_EXAMPLE", value: nil, enabled: true)
    try check(store.enabledSnapshot()["Z_EXAMPLE"] == "dummy-newline\n🙂", "enabling preserves value")
    try store.save(name: "Z_EXAMPLE", value: "replacement", enabled: true)
    try store.save(name: "z_example", value: "case-sensitive", enabled: true)
    let reloaded = CommandEnvironmentStore(storage: storage)
    try check(reloaded.list().count == 3, "upserting does not duplicate names and POSIX names are case-sensitive")
    try check(reloaded.reveal(name: "Z_EXAMPLE") == "replacement", "updates survive reloading the store")
    try store.delete(name: "Z_EXAMPLE")
    try check(store.reveal(name: "Z_EXAMPLE") == nil, "delete removes value")
    try check(store.enabledSnapshot()["Z_EXAMPLE"] == nil, "delete removes value from injection")

    let original = storage.data
    for name in ["", "9BAD", "BAD-NAME", "BAD_NAME\n", "A=B", "A\0B", "É", String(repeating: "A", count: 129)] {
      try expect(.invalidName) { try store.save(name: name, value: "dummy", enabled: true) }
    }
    for name in ["DSH_HOME", "dsh_other", "DYLD_TEST", "NODE_OPTIONS", "LD_LIBRARY_PATH", "HOME", "PATH", "TZ",
      "TMPDIR", "PWD", "BASH_ENV", "SHELLOPTS", "__proto__", "constructor"] {
      try expect(.reservedName) { try store.save(name: name, value: "dummy", enabled: true) }
    }
    try expect(.invalidValue) { try store.save(name: "DUMMY", value: "x\0y", enabled: true) }
    try expect(.payloadTooLarge) { try store.save(name: "DUMMY", value: String(repeating: "é", count: 2_049), enabled: true) }
    try check(storage.data == original, "validation failures leave storage unchanged")

    let largeStore = CommandEnvironmentStore(storage: MemoryStorage())
    let value = String(repeating: "x", count: CommandEnvironmentStore.maxValueBytes)
    for name in ["CAP_A", "CAP_B", "CAP_C"] { try largeStore.save(name: name, value: value, enabled: false) }
    try expect(.payloadTooLarge) { try largeStore.save(name: "CAP_D", value: value, enabled: true) }
    try check(largeStore.list().count == 3, "aggregate limit includes disabled entries and rejected writes are atomic")

    let manyStore = CommandEnvironmentStore(storage: MemoryStorage())
    for index in 0..<CommandEnvironmentStore.maxEntries {
      try manyStore.save(name: "ITEM_\(index)", value: "", enabled: true)
    }
    try expect(.payloadTooLarge) { try manyStore.save(name: "ONE_MORE", value: "", enabled: true) }
    try manyStore.save(name: "ITEM_0", value: "updated", enabled: true)
    try check(manyStore.reveal(name: "ITEM_0") == "updated", "at entry limit, existing names can still be updated")

    storage.data = Data("not a plist".utf8)
    try expect(.corruptStore) { _ = try store.list() }
    try expect(.corruptStore) { _ = try store.enabledSnapshot() }
    try expect(.corruptStore) { try store.save(name: "SAFE", value: "dummy", enabled: true) }
    try check(storage.data == Data("not a plist".utf8), "corrupt state is not silently overwritten")

    storage.data = try PropertyListSerialization.data(
      fromPropertyList: ["PATH": ["value": "dummy", "enabled": true]], format: .binary, options: 0)
    try expect(.corruptStore) { _ = try store.enabledSnapshot() }
    print("CommandEnvironmentStore tests passed")
  }

  private static func check(_ ok: Bool, _ context: String) throws {
    guard ok else { throw TestFailure.assertion(context) }
  }

  private static func expect(_ expected: CommandEnvironmentStore.Failure, _ block: () throws -> Void) throws {
    do {
      try block()
    } catch let actual as CommandEnvironmentStore.Failure where actual == expected {
      return
    }
    throw TestFailure.assertion("expected \(expected.code)")
  }
}
