import Darwin
import Foundation

/// Publishes one user-chosen copy to the local engine's default workspace. No
/// provider paths are returned, and existing workspace entries are not replaced.
/// The caller owns engine/guest exclusion until publish or cleanup returns.
enum ExternalWorkspaceCopy {
  enum Failure: Error { case invalidName, unavailable }

  private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
  private static let parents = ["runtime", "rootfs", "root", "workspace", "DSH-Go", "ImportedExternal"]
  private static let staging = "ExternalImportStaging"
  private static let partialSuffix = ".partial"

  static func publish(name: String, write: (Int32) throws -> Void) throws -> String {
    try publish(in: applicationSupport(), name: name, write: write)
  }

  static func publish(in support: URL, name: String, write: (Int32) throws -> Void) throws -> String {
    guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
          !name.utf8.contains(0), !name.utf8.contains(0x2f) else { throw Failure.invalidName }
    guard let supportFD = try openSupport(support) else { throw Failure.unavailable }
    defer { _ = Darwin.close(supportFD) }
    guard let stage = try openStaging(in: supportFD, create: true) else { throw Failure.unavailable }
    defer { _ = Darwin.close(stage) }

    // Descendants are walked by descriptor; no workspace symlink can redirect
    // the destination. The staging directory is not below any of these paths.
    var imports = supportFD
    defer { if imports != supportFD { _ = Darwin.close(imports) } }
    for part in parents {
      let next = try directory(part, in: imports)
      if imports != supportFD { _ = Darwin.close(imports) }
      imports = next
    }
    let stageDevice = try info(stage).st_dev
    guard try info(imports).st_dev == stageDevice else { throw Failure.unavailable }

    let id = UUID().uuidString.lowercased()
    guard id.withCString({ Darwin.mkdirat(imports, $0, 0o700) }) == 0 else { throw Failure.unavailable }
    var published = false
    defer { if !published { _ = id.withCString { Darwin.unlinkat(imports, $0, AT_REMOVEDIR) } } }
    let container = id.withCString { Darwin.openat(imports, $0, flags) }
    guard container >= 0 else { throw Failure.unavailable }
    defer { _ = Darwin.close(container) }
    guard try info(container).st_dev == stageDevice else { throw Failure.unavailable }

    let stagingName = id + partialSuffix
    let output = stagingName.withCString {
      Darwin.openat(stage, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    }
    guard output >= 0 else { throw Failure.unavailable }
    defer { _ = Darwin.close(output) }
    let created = try info(output)
    defer {
      if !published, let remaining = try? artifact(stagingName, in: stage, on: stageDevice),
         remaining.st_ino == created.st_ino {
        _ = stagingName.withCString { Darwin.unlinkat(stage, $0, 0) }
      }
    }
    try write(output)
    guard Darwin.fsync(output) == 0,
          try artifact(stagingName, in: stage, on: stageDevice).st_ino == created.st_ino
    else { throw Failure.unavailable }
    // Atomic publication of synced bytes, with no replacement or cross-volume
    // fallback. A killed process can leave an empty workspace bucket, never a
    // partial workspace file. Cleanup does not touch workspace entries.
    let installed = stagingName.withCString { source in
      name.withCString { Darwin.renameatx_np(stage, source, container, $0, UInt32(RENAME_EXCL)) }
    }
    guard installed == 0 else { throw Failure.unavailable }
    published = true
    return "DSH-Go/ImportedExternal/\(id)/\(name)"
  }

  /// Run under the shared app lease before starting Node. A full-access engine
  /// can read Application Support too, so startup must abort if cleanup fails.
  static func cleanInterruptedImports() throws {
    try cleanInterruptedImports(in: applicationSupport())
  }

  static func cleanInterruptedImports(in support: URL) throws {
    guard let supportFD = try openSupport(support) else { return }
    defer { _ = Darwin.close(supportFD) }
    guard let stage = try openStaging(in: supportFD, create: false) else { return }
    defer { _ = Darwin.close(stage) }
    let device = try info(stage).st_dev

    // Validate the entire flat staging layout before deleting anything. Only
    // our UUID-named regular, private, single-link temporary files are allowed.
    let scanFD = Darwin.openat(stage, ".", flags)
    guard scanFD >= 0 else { throw Failure.unavailable }
    guard let directory = Darwin.fdopendir(scanFD) else {
      _ = Darwin.close(scanFD)
      throw Failure.unavailable
    }
    defer { _ = Darwin.closedir(directory) }
    guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else { throw Failure.unavailable }
    var entries: [(String, ino_t)] = []
    while true {
      errno = 0
      guard let item = Darwin.readdir(directory) else {
        guard errno == 0 else { throw Failure.unavailable }
        break
      }
      // The stream can return packed dirents shorter than the full Swift struct.
      let length = Int(item.pointee.d_namlen)
      guard length > 0, length <= 255, nameOffset + length < Int(item.pointee.d_reclen)
      else { throw Failure.unavailable }
      let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(item).advanced(by: nameOffset), count: length)
      guard let name = String(bytes: bytes, encoding: .utf8) else { throw Failure.unavailable }
      if name == "." || name == ".." { continue }
      guard name.utf8.count == 36 + partialSuffix.utf8.count, name.hasSuffix(partialSuffix)
      else { throw Failure.unavailable }
      let rawID = String(name.dropLast(partialSuffix.count))
      guard let id = UUID(uuidString: rawID), id.uuidString.lowercased() == rawID
      else { throw Failure.unavailable }
      entries.append((name, try artifact(name, in: stage, on: device).st_ino))
    }
    for (name, inode) in entries {
      guard try artifact(name, in: stage, on: device).st_ino == inode,
            name.withCString({ Darwin.unlinkat(stage, $0, 0) }) == 0 else { throw Failure.unavailable }
    }
  }

  private static func applicationSupport() throws -> URL {
    guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { throw Failure.unavailable }
    return support
  }

  private static func openSupport(_ support: URL) throws -> Int32? {
    var path = support.path.utf8[...]
    guard support.isFileURL, path.first == 0x2f, !path.contains(0) else { throw Failure.unavailable }
    // Do not let a trailing slash defeat O_NOFOLLOW on the final component.
    while path.last == 0x2f { path = path.dropLast() }
    guard !path.isEmpty else { throw Failure.unavailable }
    let fd = String(decoding: path, as: UTF8.self).withCString { Darwin.open($0, flags) }
    if fd >= 0 { return fd }
    if errno == ENOENT { return nil }
    throw Failure.unavailable
  }

  private static func openStaging(in support: Int32, create: Bool) throws -> Int32? {
    let fd: Int32
    if create {
      fd = try directory(staging, in: support)
    } else {
      fd = staging.withCString { Darwin.openat(support, $0, flags) }
      if fd < 0, errno == ENOENT { return nil }
      guard fd >= 0 else { throw Failure.unavailable }
    }
    do {
      let staged = try info(fd)
      guard staged.st_dev == (try info(support)).st_dev, staged.st_uid == Darwin.geteuid(),
            staged.st_mode & mode_t(0o7077) == 0 else { throw Failure.unavailable }
      return fd
    } catch {
      _ = Darwin.close(fd)
      throw error
    }
  }

  private static func info(_ fd: Int32) throws -> stat {
    var result = stat()
    guard Darwin.fstat(fd, &result) == 0 else { throw Failure.unavailable }
    return result
  }

  private static func artifact(_ name: String, in stage: Int32, on device: dev_t) throws -> stat {
    var entry = stat()
    guard name.withCString({ Darwin.fstatat(stage, $0, &entry, AT_SYMLINK_NOFOLLOW) }) == 0,
          entry.st_dev == device, entry.st_uid == Darwin.geteuid(), entry.st_nlink == 1,
          entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
          entry.st_mode & mode_t(0o7177) == 0 else { throw Failure.unavailable }
    return entry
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
