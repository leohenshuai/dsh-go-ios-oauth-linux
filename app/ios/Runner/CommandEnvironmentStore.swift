import Foundation
import Security

/// App-local settings for command-scoped environment injection. Not a process
/// environment API; only trusted native callers should read enabledSnapshot().
final class CommandEnvironmentStore: @unchecked Sendable {
  struct Metadata: Equatable, Sendable {
    let name: String
    let enabled: Bool
  }

  enum Failure: Swift.Error, Equatable, Sendable {
    case invalidName
    case reservedName
    case invalidValue
    case payloadTooLarge
    case missingValue
    case corruptStore
    case keychain(OSStatus)

    /// Safe to expose to the settings caller; never contains user input or a value.
    var code: String {
      switch self {
      case .invalidName: return "command_env_invalid_name"
      case .reservedName: return "command_env_reserved_name"
      case .invalidValue: return "command_env_invalid_value"
      case .payloadTooLarge: return "command_env_payload_too_large"
      case .missingValue: return "command_env_missing_value"
      case .corruptStore: return "command_env_corrupt_store"
      case .keychain: return "command_env_keychain_failed"
      }
    }
  }

  // One Keychain record keeps a change atomic; operations are serialized by the
  // shared store's lock. The in-memory backend used by tests never opens Keychain.
  protocol Storage {
    func read() throws -> Data?
    func write(_ data: Data) throws
  }

  static let shared = CommandEnvironmentStore(storage: KeychainStorage())
  static let maxNameBytes = 128
  static let maxValueBytes = 4_096
  static let maxEntries = 64
  static let maxPayloadBytes = 16_384
  private static let maxRecordBytes = 32_768

  private struct Entry: Codable {
    let value: String
    let enabled: Bool
  }

  private let storage: Storage
  private let lock = NSLock()

  init(storage: Storage) {
    self.storage = storage
  }

  func list() throws -> [Metadata] {
    try locked {
      try readEntries().map { Metadata(name: $0.key, enabled: $0.value.enabled) }
        .sorted { $0.name < $1.name }
    }
  }

  /// A deliberate, by-name read for the settings UI; disabled values can be revealed.
  func reveal(name: String) throws -> String? {
    try Self.validateName(name)
    return try locked { try readEntries()[name]?.value }
  }

  /// Upsert by exact, case-sensitive name. A nil value preserves an existing
  /// value for enable/disable without requiring a reveal; an empty string is valid.
  func save(name: String, value: String?, enabled: Bool) throws {
    try Self.validateName(name)
    if let value { try Self.validateValue(value) }
    try locked {
      var entries = try readEntries()
      guard let newValue = value ?? entries[name]?.value else { throw Failure.missingValue }
      entries[name] = Entry(value: newValue, enabled: enabled)
      try writeEntries(entries)
    }
  }

  /// Deleting an absent name succeeds without writing a new record.
  func delete(name: String) throws {
    try Self.validateName(name)
    try locked {
      var entries = try readEntries()
      guard entries.removeValue(forKey: name) != nil else { return }
      try writeEntries(entries)
    }
  }

  /// Secrets for trusted native command injection only. Do not send over a UI
  /// channel, persist in launch configuration, or put into the global process env.
  func enabledSnapshot() throws -> [String: String] {
    try locked {
      try readEntries().compactMapValues { $0.enabled ? $0.value : nil }
    }
  }

  private func locked<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  private func readEntries() throws -> [String: Entry] {
    guard let data = try storage.read() else { return [:] }
    guard data.count <= Self.maxRecordBytes else { throw Failure.corruptStore }
    do {
      let entries = try PropertyListDecoder().decode([String: Entry].self, from: data)
      try Self.validatePayload(entries)
      for (name, entry) in entries {
        try Self.validateName(name)
        try Self.validateValue(entry.value)
      }
      return entries
    } catch {
      // Decoder errors can include input details; don't pass them across the boundary.
      throw Failure.corruptStore
    }
  }

  private func writeEntries(_ entries: [String: Entry]) throws {
    try Self.validatePayload(entries)
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let data: Data
    do {
      data = try encoder.encode(entries)
    } catch {
      throw Failure.corruptStore
    }
    guard data.count <= Self.maxRecordBytes else { throw Failure.payloadTooLarge }
    try storage.write(data)
  }

  private static func validatePayload(_ entries: [String: Entry]) throws {
    guard entries.count <= maxEntries else { throw Failure.payloadTooLarge }
    // Count the bytes needed by a set of NUL-terminated name=value strings.
    let bytes = entries.reduce(0) { $0 + $1.key.utf8.count + $1.value.value.utf8.count + 2 }
    guard bytes <= maxPayloadBytes else { throw Failure.payloadTooLarge }
  }

  private static let reservedPrefixes = ["DSH_", "DYLD_", "NODE_", "LD_", "BASH_FUNC_", "XDG_"]
  private static let reservedNames: Set<String> = [
    // Host paths, identity, locale/terminal defaults, and inherited launch controls.
    "PATH", "HOME", "PWD", "OLDPWD", "TMPDIR", "TMP", "TEMP", "USER", "LOGNAME", "SHELL", "TZ",
    "LANG", "LC_ALL", "LC_CTYPE", "TERM", "COLORTERM", "NO_COLOR", "COLUMNS", "LINES",
    "ENV", "BASH_ENV", "BASHOPTS", "SHELLOPTS", "PROMPT_COMMAND", "PS4", "IFS", "CDPATH", "FPATH", "ZDOTDIR",
    "LIBPATH", "SHLIB_PATH", "GCONV_PATH", "LOCPATH", "GLIBC_TUNABLES", "OPENSSL_CONF", "OPENSSL_MODULES",
    "PYTHONHOME", "PYTHONPATH", "RUBYLIB", "RUBYOPT", "PERL5LIB", "PERL5OPT", "PERLLIB",
    "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS",
    // Environment dictionaries may cross into JavaScript object handling.
    "__PROTO__", "CONSTRUCTOR", "PROTOTYPE",
  ]

  private static func validateName(_ name: String) throws {
    func isLetterOrUnderscore(_ byte: UInt8) -> Bool {
      (65...90).contains(byte) || (97...122).contains(byte) || byte == 95
    }
    let bytes = name.utf8
    guard bytes.count <= maxNameBytes, let first = bytes.first, isLetterOrUnderscore(first),
      bytes.dropFirst().allSatisfy({ isLetterOrUnderscore($0) || (48...57).contains($0) })
    else { throw Failure.invalidName }

    let upper = name.uppercased()  // ASCII by this point.
    guard !reservedNames.contains(upper), !reservedPrefixes.contains(where: { upper.hasPrefix($0) }) else {
      throw Failure.reservedName
    }
  }

  private static func validateValue(_ value: String) throws {
    guard value.utf8.count <= maxValueBytes else { throw Failure.payloadTooLarge }
    guard !value.utf8.contains(0) else { throw Failure.invalidValue }
  }

  private struct KeychainStorage: Storage {
    private var query: [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dsh-go.command-environment",
        kSecAttrAccount as String: "settings-v1",
        kSecAttrSynchronizable as String: false,
      ]
    }

    func read() throws -> Data? {
      var lookup = query
      lookup[kSecMatchLimit as String] = kSecMatchLimitOne
      lookup[kSecReturnData as String] = true
      var result: CFTypeRef?
      let status = SecItemCopyMatching(lookup as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess else { throw Failure.keychain(status) }
      guard let data = result as? Data else { throw Failure.corruptStore }
      return data
    }

    func write(_ data: Data) throws {
      let attributes: [String: Any] = [
        // Keep local command execution available while the App is permitted to
        // continue in the background, but do not sync or migrate the record.
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        kSecValueData as String: data,
      ]
      var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
      if status == errSecItemNotFound {
        var item = query
        item.merge(attributes) { _, replacement in replacement }
        status = SecItemAdd(item as CFDictionary, nil)
      }
      guard status == errSecSuccess else { throw Failure.keychain(status) }
    }
  }
}
