import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart' show ImageAttachment;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show ImageConfiguration, MemoryImage, ResizeImage, ResizeImagePolicy, imageCache;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../l10n/l10n.dart';
import 'attachment_files_ohos.dart';
import 'connection_state.dart';

/// Something picked in the composer and not sent yet.
///
/// Images DSH takes inline (png, jpeg, webp, gif) ride in the prompt itself;
/// anything else is staged first (`fileUploads/upload`, or a streamed binary
/// upload on hosts that support it) and referenced by its receipt. Which one
/// is decided from the bytes, not the file name.
class DraftAttachment {
  DraftAttachment({required this.name, required Uint8List bytes, this.mediaType})
    : _bytes = bytes, _file = null, _size = bytes.length, id = _nextId++;

  DraftAttachment._file(this.name, File file, int length)
    : _file = file, _size = length, _bytes = null, mediaType = null, id = _nextId++ {
    _cleanup.attach(this, file.parent.path, detach: this);
  }

  factory DraftAttachment.sniff(String name, Uint8List bytes) =>
      DraftAttachment(name: name, bytes: bytes, mediaType: inlineImageType(bytes));

  static int _nextId = 0;
  // Draft attachments are owned by the UI isolate and are not persisted.
  // Before its first spool, reclaim files left by a killed previous run. This
  // shared future must not outlive the private event queue that initialized it.
  static final Future<void> _spoolReady = Zone.root.run(_reclaimAbandonedSpools);
  static Future<void> _reclaimAbandonedSpools() async {
    try {
      await for (final entry in Directory.systemTemp.list(followLinks: false)) {
        if (entry is! Directory || !entry.path.split(Platform.pathSeparator).last.startsWith('dsh-attachment-')) continue;
        try { await entry.delete(recursive: true); } on FileSystemException { /* Best effort cache cleanup. */ }
      }
    } on FileSystemException {
      // Cache enumeration itself can fail transiently; never poison the
      // process-wide ready future and disable all later attachment picks.
    }
  }
  static final _cleanup = Finalizer<String>((path) {
    unawaited(Directory(path).delete(recursive: true).catchError((Object _) => Directory(path)));
  });

  final int id;
  final String name;
  final Uint8List? _bytes;
  final File? _file;
  final int _size;
  final String? mediaType;

  /// Only inline images and old in-memory callers expose bytes. Ordinary
  /// picked files must go through openRead(), never a whole-file allocation.
  Uint8List get bytes => _bytes ?? (throw StateError('File attachment is streamed'));
  Stream<List<int>> openRead() => _file?.openRead() ?? Stream.value(bytes);
  bool get isImage => mediaType != null;
  int get size => _size;
  int get memoryBytes => _bytes?.length ?? 0;

  /// For carriers whose *protocol* needs an inline frame. Reject before read.
  Future<Uint8List> readBounded(int limit) async {
    if (size > limit) throw StateError('This Host/carrier requires an inline file smaller than $limit bytes');
    final builder = BytesBuilder(copy: false);
    await for (final chunk in openRead()) {
      if (chunk.length > limit - builder.length) throw StateError('Attachment grew beyond inline carrier limit');
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Explicitly release a rejected/abandoned selection. Accepted drafts retain
  /// their file for retry; the finalizer releases it after the last reference.
  Future<void> dispose() async {
    final file = _file;
    if (file == null) return;
    _cleanup.detach(this);
    try { await file.parent.delete(recursive: true); } on FileSystemException { /* Already removed. */ }
  }

  /// Streams a provider into an owned spool. Every write is awaited (IOSink.add
  /// alone is not backpressure). Only a 12-byte signature is retained. A failed
  /// read, a too-large image or a cancelled source removes the partial spool.
  static Future<DraftAttachment> fromStream(String name, Stream<List<int>> stream) async {
    await _spoolReady;
    final dir = await Directory.systemTemp.createTemp('dsh-attachment-');
    final file = File('${dir.path}/body');
    RandomAccessFile? output;
    var retained = false;
    try {
      output = await file.open(mode: FileMode.write);
      final prefix = BytesBuilder();
      var size = 0;
      String? type;
      await for (final chunk in stream) {
        if (prefix.length < 12) prefix.add(chunk.take(12 - prefix.length).toList());
        type = inlineImageType(prefix.toBytes());
        size += chunk.length;
        if (type != null && size > maxImageBytes) throw FormatException(appL10n.stateAttachmentImageLimit(name));
        await output.writeFrom(chunk);
      }
      await output.close();
      output = null;
      if (size == 0) throw FormatException(appL10n.stateAttachmentEmpty(name));
      if (type != null) return DraftAttachment(name: name, bytes: await file.readAsBytes(), mediaType: type);
      final attachment = DraftAttachment._file(name, file, size);
      retained = true;
      return attachment;
    } finally {
      try {
        await output?.close();
      } finally {
        if (!retained) {
          try { await dir.delete(recursive: true); } on FileSystemException { /* Already removed. */ }
        }
      }
    }
  }
}

/// Valid file picks plus the first rejected item, so an unreadable or oversized
/// file does not discard the rest of a multi-selection.
class PickedAttachments {
  const PickedAttachments(this.attachments, {this.problem});

  final List<DraftAttachment> attachments;
  final String? problem;
}

/// DSH's inline image limit (`SessionProjections.imageLimits` default).
const maxImageBytes = 20 * 1024 * 1024;

/// Legacy OHOS native picker budget; not a chat/file upload admission limit.
/// iOS/Android file picker streams ordinary files into owned disk spools.
const maxFileBytes = 200 * 1024 * 1024;

/// At most this many attachments per message (DSH allows 20 images).
const maxAttachments = 9;

/// Bytes retained in the heap by inline images/legacy in-memory callers.
/// Disk-backed ordinary files do not consume this memory budget.
const maxMessageBytes = 400 * 1024 * 1024;

/// Media type when [bytes] is an image DSH accepts inline, else null.
String? inlineImageType(Uint8List bytes) {
  bool at(int offset, List<int> sig) {
    if (bytes.length < offset + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[offset + i] != sig[i]) return false;
    }
    return true;
  }

  if (at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return 'image/png';
  }
  if (at(0, const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (at(0, const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (at(0, const [0x52, 0x49, 0x46, 0x46]) && at(8, const [0x57, 0x45, 0x42, 0x50])) {
    return 'image/webp';
  }
  return null;
}

/// "1.2 MB", "860 KB", "12 B".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  final mb = bytes / (1024 * 1024);
  return '${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB';
}

/// Why [a] can't be attached, or null when it can.
String? attachmentProblem(DraftAttachment a) {
  if (a.size == 0) return appL10n.stateAttachmentEmpty(a.name);
  if (a.isImage && a.size > maxImageBytes) {
    return appL10n.stateAttachmentImageLimit(a.name);
  }
  // Legacy in-memory callers still need a per-file heap guard. Ordinary
  // disk-backed picks have memoryBytes == 0 and remain size-unrestricted.
  if (!a.isImage && a.memoryBytes > maxFileBytes) {
    return appL10n.stateAttachmentFileLimit(a.name);
  }
  return null;
}

/// Bytes held by [attachments], counted against [maxMessageBytes].
int totalAttachmentBytes(Iterable<DraftAttachment> attachments) {
  var total = 0;
  for (final a in attachments) {
    total += a.memoryBytes;
  }
  return total;
}

/// Why [a] can't join a message already holding [heldBytes], or null when it
/// fits. Checked in every path that grows the tray, so repeated picks cannot
/// pile past [maxMessageBytes] (or [limit], a smaller carrier such as the web
/// page's composer).
String? attachmentBudgetProblem(int heldBytes, DraftAttachment a, {int limit = maxMessageBytes}) =>
    heldBytes + a.memoryBytes > limit ? appL10n.stateAttachmentTotalLimit : null;

/// The system pickers behind the composer's ＋ menu. Tests swap in a fake.
abstract class AttachmentPicker {
  Future<List<DraftAttachment>> pickImages({required int limit});
  Future<DraftAttachment?> takePhoto();

  /// [heldBytes] is what the tray already holds: the picker refuses to retain
  /// more once the message's byte budget is spent, before opening a file.
  Future<PickedAttachments> pickFiles({int limit = maxAttachments, int heldBytes = 0});

  /// A small text file (an SSH private key); null when cancelled.
  Future<String?> pickTextFile({int maxBytes = 64 * 1024});
}

class DeviceAttachmentPicker implements AttachmentPicker {
  const DeviceAttachmentPicker();

  // Phone photos are 12–50 MP; the model gains nothing past ~2.5k on the long
  // side and the upload shrinks tenfold. Re-encoding also turns HEIC into JPEG.
  static const _maxSide = 2560.0;
  static const _quality = 88;

  @override
  Future<List<DraftAttachment>> pickImages({required int limit}) async {
    final picked = await ImagePicker().pickMultiImage(
      maxWidth: _maxSide,
      maxHeight: _maxSide,
      imageQuality: _quality,
      limit: limit,
      // No location/EXIF access needed: skips the media-location permission.
      requestFullMetadata: false,
    );
    return [for (final x in picked.take(limit)) DraftAttachment.sniff(x.name, await x.readAsBytes())];
  }

  @override
  Future<DraftAttachment?> takePhoto() async {
    final x = await ImagePicker().pickImage(
      source: ImageSource.camera,
      maxWidth: _maxSide,
      maxHeight: _maxSide,
      imageQuality: _quality,
      requestFullMetadata: false,
    );
    if (x == null) return null;
    return DraftAttachment.sniff(x.name, await x.readAsBytes());
  }

  @override
  Future<PickedAttachments> pickFiles({int limit = maxAttachments, int heldBytes = 0}) async => _readAttachmentFiles(
    (await FilePicker.pickFiles()).map(_AttachmentFileInput.platform),
    limit: limit,
    heldBytes: heldBytes,
  );

  @override
  Future<String?> pickTextFile({int maxBytes = 64 * 1024}) async {
    final file = await FilePicker.pickFile();
    return file == null ? null : _readAttachmentText(_AttachmentFileInput.platform(file), maxBytes: maxBytes);
  }
}

// Both backends use the same bounded Dart reader. Android's FilePicker source
// and its metadata/stream behavior remain unchanged.
class _AttachmentFileInput {
  _AttachmentFileInput(this.name, this.lengthSync, this.readAsByteStream);
  _AttachmentFileInput.platform(PlatformFile file) : this(file.name, file.lengthSync, file.readAsByteStream);
  final String name;
  final int? Function() lengthSync;
  final Stream<Uint8List> Function() readAsByteStream;
}

Future<PickedAttachments> _readAttachmentFiles(
  Iterable<_AttachmentFileInput> picked, {
  required int limit,
  required int heldBytes,
}) async {
  final accepted = <DraftAttachment>[];
  var usedBytes = heldBytes;
  String? problem;
  for (final file in picked) {
    if (accepted.length >= limit) {
      problem ??= appL10n.chatAttachmentLimit(maxAttachments);
      break;
    }
    DraftAttachment? attachment;
    try {
      attachment = await DraftAttachment.fromStream(file.name, file.readAsByteStream());
      final issue = attachmentProblem(attachment) ?? attachmentBudgetProblem(usedBytes, attachment);
      if (issue != null) {
        problem ??= issue;
        await attachment.dispose();
      } else {
        accepted.add(attachment);
        usedBytes += attachment.memoryBytes;
      }
    } on FormatException catch (error) {
      problem ??= error.message;
      await attachment?.dispose();
    } catch (_) {
      problem ??= appL10n.stateShareReadFailed(file.name);
      await attachment?.dispose();
    }
  }
  return PickedAttachments(accepted, problem: problem);
}

// OHOS consumes private native cache files before the channel releases them.
// Retain its original bounded byte/budget contract; iOS/Android keep spooling.
Future<PickedAttachments> _readOhosAttachmentFiles(
  Iterable<_AttachmentFileInput> picked, {
  required int limit,
  required int heldBytes,
}) async {
  final accepted = <DraftAttachment>[];
  var usedBytes = heldBytes;
  String? problem;
  for (final file in picked) {
    if (accepted.length >= limit) {
      problem ??= appL10n.chatAttachmentLimit(maxAttachments);
      break;
    }
    final length = file.lengthSync();
    if (length != null && length > maxFileBytes) {
      problem ??= appL10n.stateAttachmentFileLimit(file.name);
      continue;
    }
    if (length != null && usedBytes + length > maxMessageBytes) {
      problem ??= appL10n.stateAttachmentTotalLimit;
      continue;
    }
    final bytes = BytesBuilder(copy: false);
    final prefix = Uint8List(12);
    var prefixLength = 0;
    String? mediaType;
    var tooLarge = false;
    var overMessageBudget = false;
    try {
      await for (final chunk in file.readAsByteStream()) {
        final take = (prefix.length - prefixLength).clamp(0, chunk.length);
        prefix.setRange(prefixLength, prefixLength + take, chunk);
        prefixLength += take;
        mediaType = inlineImageType(Uint8List.sublistView(prefix, 0, prefixLength));
        final budget = mediaType == null ? maxFileBytes : maxImageBytes;
        if ((length != null && length > budget) || chunk.length > budget - bytes.length) {
          tooLarge = true;
          break;
        }
        if (chunk.length > maxMessageBytes - usedBytes - bytes.length) {
          tooLarge = true;
          overMessageBudget = true;
          break;
        }
        bytes.add(chunk);
      }
    } on Exception {
      problem ??= appL10n.stateShareReadFailed(file.name);
      continue;
    }
    if (tooLarge) {
      problem ??= overMessageBudget
          ? appL10n.stateAttachmentTotalLimit
          : (mediaType == null
                ? appL10n.stateAttachmentFileLimit(file.name)
                : appL10n.stateAttachmentImageLimit(file.name));
      continue;
    }
    final attachment = DraftAttachment(name: file.name, bytes: bytes.takeBytes(), mediaType: mediaType);
    final issue = attachmentProblem(attachment) ?? attachmentBudgetProblem(usedBytes, attachment);
    if (issue != null) {
      problem ??= issue;
    } else {
      accepted.add(attachment);
      usedBytes += attachment.size;
    }
  }
  return PickedAttachments(accepted, problem: problem);
}

Future<String> _readAttachmentText(_AttachmentFileInput f, {required int maxBytes}) async {
  // Picker metadata can be absent or stale. It is only an early rejection;
  // enforce the byte budget on the stream before retaining each chunk.
  final length = f.lengthSync();
  if (length != null && length > maxBytes) {
    throw FormatException(appL10n.statePrivateKeyTooLarge);
  }
  final bytes = BytesBuilder();
  await for (final chunk in f.readAsByteStream()) {
    if (chunk.length > maxBytes - bytes.length) {
      // Leaving await-for cancels the source instead of reading the tail.
      throw FormatException(appL10n.statePrivateKeyTooLarge);
    }
    bytes.add(chunk);
  }
  return utf8.decode(bytes.takeBytes(), allowMalformed: true);
}

/// OH uses public ArkTS document grants and owned local cache files. Photos
/// keep the existing image-picker path; no URI is converted into a Dart path.
class OhosAttachmentPicker extends DeviceAttachmentPicker {
  const OhosAttachmentPicker();
  static const _files = OhosAttachmentFiles();

  @override
  Future<PickedAttachments> pickFiles({int limit = maxAttachments, int heldBytes = 0}) async {
    if (limit <= 0) return PickedAttachments(const [], problem: appL10n.chatAttachmentLimit(maxAttachments));
    if (heldBytes >= maxMessageBytes) return PickedAttachments(const [], problem: appL10n.stateAttachmentTotalLimit);
    return _files.consume(
      limit: limit.clamp(1, maxAttachments),
      maxFileBytes: maxFileBytes,
      maxTotalBytes: (maxMessageBytes - heldBytes).clamp(0, maxMessageBytes),
      maxImageBytes: maxImageBytes,
      allowEmpty: false,
      use: (entries) async {
        final accepted = <DraftAttachment>[];
        String? problem;
        var used = heldBytes;
        for (final entry in entries) {
          if (accepted.length >= limit) {
            problem ??= appL10n.chatAttachmentLimit(maxAttachments);
            break;
          }
          if (entry.problem != null) {
            problem ??= _nativeAttachmentProblem(entry);
            continue;
          }
          final selected = await _readOhosAttachmentFiles(
            [_AttachmentFileInput(entry.name, () => entry.size, entry.readAsByteStream)],
            limit: 1,
            heldBytes: used,
          );
          problem ??= selected.problem;
          accepted.addAll(selected.attachments);
          used += totalAttachmentBytes(selected.attachments);
        }
        return PickedAttachments(accepted, problem: problem);
      },
    );
  }

  @override
  Future<String?> pickTextFile({int maxBytes = 64 * 1024}) async => _files.consume(
    limit: 1,
    maxFileBytes: maxBytes.clamp(0, maxFileBytes),
    maxTotalBytes: maxBytes.clamp(0, maxFileBytes),
    maxImageBytes: 0,
    allowEmpty: true,
    use: (entries) async {
      if (entries.isEmpty) return null;
      final entry = entries.first;
      if (entry.problem == 'file_too_large' || entry.problem == 'total_too_large') {
        throw FormatException(appL10n.statePrivateKeyTooLarge);
      }
      if (entry.problem != null) {
        throw PlatformException(code: 'ohos_attachment_io', message: appL10n.chatOpenAttachmentFailed);
      }
      return _readAttachmentText(
        _AttachmentFileInput(entry.name, () => entry.size, entry.readAsByteStream),
        maxBytes: maxBytes,
      );
    },
  );
}

String _nativeAttachmentProblem(OhosAttachmentFile file) => switch (file.problem) {
  'file_too_large' => appL10n.stateAttachmentFileLimit(file.name),
  'image_too_large' => appL10n.stateAttachmentImageLimit(file.name),
  'total_too_large' => appL10n.stateAttachmentTotalLimit,
  'too_many' => appL10n.chatAttachmentLimit(maxAttachments),
  'empty' => appL10n.stateAttachmentEmpty(file.name),
  _ => appL10n.chatOpenAttachmentFailed,
};

AttachmentPicker createAttachmentPicker({String? operatingSystem}) =>
    (operatingSystem ?? (kIsWeb ? 'web' : Platform.operatingSystem)) == 'ohos'
    ? const OhosAttachmentPicker()
    : const DeviceAttachmentPicker();

final attachmentPickerProvider = Provider<AttachmentPicker>((ref) => createAttachmentPicker());

// Widths each sent image's thumbnail was decoded at. A refetch returns a new
// array and [MemoryImage] matches bytes by identity, so once these bytes are
// dropped their cache entries can never be hit again: evict them.
final _thumbnailWidths = Expando<Set<int>>();

MemoryImage sessionThumbnail(Uint8List bytes, int width) {
  (_thumbnailWidths[bytes] ??= {}).add(width);
  return MemoryImage(bytes);
}

void _evictSessionThumbnails(Uint8List bytes) {
  for (final width in _thumbnailWidths[bytes] ?? const <int>{}) {
    final image = ResizeImage(MemoryImage(bytes), width: width, policy: ResizeImagePolicy.fit);
    unawaited(image.obtainKey(ImageConfiguration.empty).then((key) => imageCache.evict(key, includeLive: false)));
  }
}

/// Bytes of an image a session's log refers to (`session/attachment`), for
/// thumbnails of sent messages. Dropped once no bubble shows it.
final sessionImageProvider = FutureProvider.autoDispose.family<Uint8List, (String, ImageAttachment)>((ref, key) async {
  final (sessionId, attachment) = key;
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  if (client == null) throw StateError(appL10n.commonNotConnected);
  // Scrolling a bubble out and back shouldn't refetch; let it go a bit later.
  final link = ref.keepAlive();
  Timer? release;
  ref.onCancel(() => release = Timer(const Duration(seconds: 30), link.close));
  ref.onResume(() => release?.cancel());
  ref.onDispose(() => release?.cancel());
  final bytes = (await client.attachment(sessionId, attachment)).bytes;
  if (ref.mounted) ref.onDispose(() => _evictSessionThumbnails(bytes));
  return bytes;
});
