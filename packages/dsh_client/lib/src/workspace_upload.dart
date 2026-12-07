import 'dart:async';

/// A file published by the Host into the session's current workspace.
/// Unlike a staged attachment, it has no file receipt to pass to a prompt.
class WorkspaceUploadedFile {
  const WorkspaceUploadedFile({required this.name, required this.path, required this.bytes});

  final String name;
  final String path;
  final int bytes;
}

/// Optional file-stream capability. The carrier keeps its own wire ceiling;
/// that ceiling is not the chat attachment picker admission policy.
abstract interface class WorkspaceUploadStreamCarrier implements WorkspaceUploadCarrier {
  Future<WorkspaceUploadedFile> uploadWorkspaceFileStream(
    String sessionId, Stream<List<int>> source, {required int length, required String name});
}

/// Optional carrier support for uploading directly to a session's workspace.
abstract interface class WorkspaceUploadCarrier {
  /// Capability of the current authenticated connection, never a cached Host.
  bool get supportsWorkspaceUpload;

  /// Absolute protocol ceiling; the Host can enforce a smaller live limit.
  int get maxWorkspaceUploadBytes;

  Future<WorkspaceUploadedFile> uploadWorkspaceFile(String sessionId, List<int> bytes, {required String name});
}
