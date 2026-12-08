import Flutter
import UIKit
import UniformTypeIdentifiers

/// App-owned Settings channel. Only the system picker can supply a folder URL.
/// Browsing returns only bounded child metadata, never raw paths or bookmarks.
@MainActor
final class ExternalFoldersChannel: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private let channel: FlutterMethodChannel
  private let bookmarks: ExternalFolderBookmarks
  private let acquireGate: () throws -> (() -> Void)
  private let io = DispatchQueue(label: "dsh.external-folders")

  // Pending from presentation until cancellation or until the worker returns.
  // The picker identity is cleared as soon as selection is accepted, so stale
  // picker callbacks can't cancel work that is already registering a bookmark.
  private var pending: FlutterResult?
  private var shownPicker: UIDocumentPickerViewController?

  /// Retain one channel per messenger. Share the app-owned registry with native
  /// callers; don't create extra registry instances for the same store.
  ///
  /// `acquireGate` runs synchronously on the worker. It must atomically exclude
  /// same-process runtime/guest work and new starts, or throw without taking
  /// ownership. Its returned release runs once on that worker after `add` has
  /// closed the security scope. Neither a status check nor a no-op is a gate.
  /// Any future native resolver must use the same exclusion before resolution
  /// and through scope teardown; this channel does not resolve bookmarks.
  init(
    messenger: any FlutterBinaryMessenger,
    bookmarks: ExternalFolderBookmarks,
    acquireGate: @escaping () throws -> (() -> Void)
  ) {
    self.bookmarks = bookmarks
    self.acquireGate = acquireGate
    channel = FlutterMethodChannel(name: "dsh/external-folders", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      DispatchQueue.main.async {
        guard let self else { return result(Self.failure("unavailable")) }
        self.handle(call, result: result)
      }
    }
  }

  deinit {
    // Work after a selection retains the channel until its real outcome is
    // sent. Only a still-waiting presentation can be abandoned at teardown.
    if let pending {
      let picker = shownPicker
      DispatchQueue.main.async {
        if picker?.presentingViewController != nil { picker?.dismiss(animated: false) }
        pending(Self.failure("unavailable"))
      }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let noArguments = call.arguments == nil || call.arguments is NSNull
    switch call.method {
    case "pick":
      guard noArguments else { return result(Self.failure("invalid")) }
      pick(result: result)
    case "list":
      guard noArguments else { return result(Self.failure("invalid")) }
      // Stored metadata only: does not resolve or check provider access.
      io.async { [bookmarks] in
        let rows = bookmarks.list().map { item -> [String: Any] in
          var row: [String: Any] = ["id": item.id.uuidString, "name": item.displayName]
          if let mount = item.mount {
            row["alias"] = mount.alias
            row["guestPath"] = mount.guestPath
            row["writable"] = mount.writable
          }
          return row
        }
        DispatchQueue.main.async { result(rows) }
      }
    case "browse":
      guard let args = call.arguments as? [String: Any], args.count == 2,
        let rawID = args["id"] as? String, rawID.utf8.count == 36,
        let id = UUID(uuidString: rawID),
        let components = args["components"] as? [String], components.count <= 32
      else { return result(Self.failure("invalid")) }
      io.async { [bookmarks, acquireGate] in
        let outcome = Result<[[String: Any]], Error> {
          let release: () -> Void
          do { release = try acquireGate() } catch { throw GateUnavailable() }
          defer { release() }
          var entries: [ExternalFolderContents.Entry] = []
          try bookmarks.withFolderAccess(id: id) { root in
            entries = try ExternalFolderContents.list(rootURL: root, components: components)
          }
          return entries.map { entry in
            var row: [String: Any] = ["name": entry.name, "isDirectory": entry.isDirectory]
            if let bytes = entry.bytes { row["bytes"] = bytes }
            return row
          }
        }
        DispatchQueue.main.async {
          switch outcome {
          case .success(let rows): result(rows)
          case .failure(let error): result(Self.reply(to: .failure(error)))
          }
        }
      }
    case "copyIntoWorkspace":
      guard EngineChannel.isBundled else { return result(Self.failure("unavailable")) }
      guard let args = call.arguments as? [String: Any], args.count == 2,
        let rawID = args["id"] as? String, rawID.utf8.count == 36,
        let id = UUID(uuidString: rawID),
        let components = args["components"] as? [String], components.count <= 32,
        let name = components.last
      else { return result(Self.failure("invalid")) }
      io.async { [bookmarks] in
        let outcome = Result<String, Error> {
          let release: () -> Void
          do { release = try EngineChannel.acquireExternalCopyGate() } catch { throw GateUnavailable() }
          defer { release() }
          var copiedPath: String?
          try bookmarks.withFolderAccess(id: id) { root in
            copiedPath = try ExternalWorkspaceCopy.publish(name: name) { output in
              _ = try ExternalFolderImport.copy(rootURL: root, components: components, to: output)
            }
          }
          guard let copiedPath else { throw ExternalWorkspaceCopy.Failure.unavailable }
          return copiedPath
        }
        DispatchQueue.main.async {
          switch outcome {
          case .success(let relativePath): result(relativePath)
          case .failure(let error): result(Self.reply(to: .failure(error)))
          }
        }
      }
    case "configureMount":
      guard let args = call.arguments as? [String: Any],
        let rawID = args["id"] as? String, rawID.utf8.count == 36,
        let id = UUID(uuidString: rawID),
        let enabled = args["enabled"] as? Bool
      else { return result(Self.failure("invalid")) }
      let policy: ExternalFolderMountPolicy?
      if enabled {
        guard args.count == 4, let alias = args["alias"] as? String,
          alias.utf8.count <= 128, let writable = args["writable"] as? Bool,
          let mount = try? ExternalFolderMountPolicy(alias: alias, writable: writable)
        else { return result(Self.failure("invalid")) }
        policy = mount
      } else {
        guard args.count == 2 else { return result(Self.failure("invalid")) }
        policy = nil
      }
      io.async { [bookmarks, acquireGate] in
        let outcome = Result<Void, Error> {
          let release: () -> Void
          do { release = try acquireGate() } catch { throw GateUnavailable() }
          defer { release() }
          try bookmarks.configureMount(id: id, policy: policy)
        }
        DispatchQueue.main.async { result(Self.reply(to: outcome)) }
      }
    case "remove":
      guard let args = call.arguments as? [String: Any], args.count == 1,
        let rawID = args["id"] as? String, rawID.utf8.count == 36,
        let id = UUID(uuidString: rawID)
      else { return result(Self.failure("invalid")) }
      // An enabled mount must be idle before its grant can be forgotten. No
      // provider access or source deletion is performed by this operation.
      io.async { [bookmarks, acquireGate] in
        let outcome = Result<Void, Error> {
          if bookmarks.list().first(where: { $0.id == id })?.mount != nil {
            let release: () -> Void
            do { release = try acquireGate() } catch { throw GateUnavailable() }
            defer { release() }
            try bookmarks.remove(id: id)
          } else {
            try bookmarks.remove(id: id)
          }
        }
        DispatchQueue.main.async { result(Self.reply(to: outcome)) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func pick(result: @escaping FlutterResult) {
    guard pending == nil else { return result(Self.failure("busy")) }
    guard UIApplication.shared.applicationState == .active,
      let presenter = topViewController(),
      presenter.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
      !presenter.isBeingPresented, !presenter.isBeingDismissed,
      presenter.transitionCoordinator == nil
    else { return result(Self.failure("unavailable")) }

    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
    picker.allowsMultipleSelection = false
    picker.delegate = self
    shownPicker = picker
    pending = result
    presenter.present(picker, animated: true)
    picker.presentationController?.delegate = self
    // UIKit can decline a presentation (for example, if the presenter has
    // detached). Don't leave the Flutter request pending with no picker shown.
    DispatchQueue.main.async { [weak self] in
      guard picker.presentingViewController == nil else { return }
      self?.finishPick(picker, value: Self.failure("unavailable"))
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard shownPicker === controller else { return }
    guard !urls.isEmpty else { return finishPick(controller, value: nil) }
    guard urls.count == 1, let url = urls.first else {
      return finishPick(controller, value: Self.failure("invalid"))
    }
    shownPicker = nil
    io.async { [self, bookmarks, acquireGate] in
      let outcome = Result<Void, Error> {
        let release: () -> Void
        do {
          release = try acquireGate()
        } catch {
          throw GateUnavailable()
        }
        defer { release() }
        try bookmarks.add(pickedFolderURL: url, displayName: Self.safeDisplayName(url.lastPathComponent))
      }
      DispatchQueue.main.async { self.finishPick(nil, value: Self.reply(to: outcome)) }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishPick(controller, value: nil)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard let picker = presentationController.presentedViewController as? UIDocumentPickerViewController else { return }
    finishPick(picker, value: nil)
  }

  private func finishPick(_ picker: UIDocumentPickerViewController?, value: FlutterError?) {
    guard shownPicker === picker else { return }
    let result = pending
    pending = nil
    shownPicker = nil
    result?(value)
  }

  private struct GateUnavailable: Error {}

  private static func reply(to outcome: Result<Void, Error>) -> FlutterError? {
    switch outcome {
    case .success: return nil
    case .failure(let error):
      if error is GateUnavailable { return failure("engine_busy") }
      if (error as? ExternalFolderImport.CopyError) == .sizeLimitExceeded { return failure("file_too_large") }
      switch error as? ExternalFolderBookmarks.RegistryError {
      case .some(.limitReached): return failure("limit")
      case .some(.busy): return failure("busy")
      case .some(.notRegistered): return failure("not_found")
      default: return failure("failed")
      }
    }
  }

  nonisolated private static func failure(_ code: String) -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }

  nonisolated private static func safeDisplayName(_ rawName: String) -> String {
    // Match the registry's display-only alphabet and UTF-8 byte limit. This is
    // a name derived from the selected URL, never a lookup key or a path.
    let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters)
      .union(CharacterSet(charactersIn: " -_."))
    var bytes = 0
    var label = ""
    for original in rawName.unicodeScalars {
      let scalar: Unicode.Scalar = allowed.contains(original) ? original : "_"
      bytes += String(scalar).utf8.count
      if bytes > 128 { break }
      label.unicodeScalars.append(scalar)
    }
    label = label.trimmingCharacters(in: .whitespacesAndNewlines)
    return label.isEmpty || label == "." || label == ".." ? "Folder" : label
  }
}
