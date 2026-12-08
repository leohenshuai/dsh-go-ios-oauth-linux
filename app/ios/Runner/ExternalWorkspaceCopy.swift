import Darwin
import Foundation

/// Publishes one user-chosen copy to the local engine's default workspace. No
/// provider paths are returned, and existing workspace entries are not replaced.
/// The caller owns engine/guest exclusion until this operation returns.
enum ExternalWorkspaceCopy {
  enum Failure: Error { case invalidName, unavailable }

  private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
  private static let parents = ["runtime", "rootfs", "root", "workspace", "DSH-Go", "ImportedExternal"]

  static func publish(name: String, write: (Int32) throws -> Void) throws -> String {
    let support = try FileManager.default.url(for: .applicationSupportDirectory,
      in: .userDomainMask, appropriateFor: nil, create: false)
    return try publish(in: support, name: name, write: write)
  }

  static func publish(in support: URL, name: String, write: (Int32) throws -> Void) throws -> String {
    guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
          !name.utf8.contains(0), !name.contains("/") else { throw Failure.invalidName }
    guard support.isFileURL else { throw Failure.unavailable }
    // The App, not Dart or the bookmark provider, supplies Application Support.
    // Descendants are walked by descriptor; no folder supplied by a command can
    // redirect the destination via a workspace symlink.
    var fd = support.path.withCString { Darwin.open($0, flags) }
    guard fd >= 0 else { throw Failure.unavailable }
    defer { _ = Darwin.close(fd) }
    for part in parents {
      let next = try directory(part, in: fd)
      _ = Darwin.close(fd)
      fd = next
    }

    let id = UUID().uuidString.lowercased()
    guard id.withCString({ Darwin.mkdirat(fd, $0, 0o700) }) == 0 else { throw Failure.unavailable }
    var published = false
    defer { if !published { _ = id.withCString { Darwin.unlinkat(fd, $0, AT_REMOVEDIR) } } }
    let container = id.withCString { Darwin.openat(fd, $0, flags) }
    guard container >= 0 else { throw Failure.unavailable }
    defer { _ = Darwin.close(container) }

    var stagingName = ".\(id).partial"
    if stagingName == name { stagingName += ".tmp" }
    let output = stagingName.withCString {
      Darwin.openat(container, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    }
    guard output >= 0 else { throw Failure.unavailable }
    defer {
      _ = Darwin.close(output)
      _ = stagingName.withCString { Darwin.unlinkat(container, $0, 0) }
    }
    try write(output)
    guard Darwin.fsync(output) == 0 else { throw Failure.unavailable }
    // Publish only complete bytes, atomically and without replacing an
    // existing name. This also works when the iOS sandbox denies hard links.
    let installed = stagingName.withCString { source in
      name.withCString { Darwin.renameatx_np(container, source, container, $0, UInt32(RENAME_EXCL)) }
    }
    guard installed == 0 else { throw Failure.unavailable }
    published = true
    return "DSH-Go/ImportedExternal/\(id)/\(name)"
  }

  private static func directory(_ name: String, in parent: Int32) throws -> Int32 {
    let child = name.withCString { component -> Int32 in
      if Darwin.mkdirat(parent, component, 0o700) != 0 && errno != EEXIST { return -1 }
      return Darwin.openat(parent, component, flags)
    }
    guard child >= 0 else { throw Failure.unavailable }
    return child
  }
}
