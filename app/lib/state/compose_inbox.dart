// What waits for the new-chat composer from outside the chat screen — a
// share from another app, a file opened with the app, a launcher shortcut,
// the Quick Settings tile (routed by lib/ui/shell/system_entry_host.dart).
//
// The chat screen takes the head of the queue once its saved drafts are in
// ([readyComposeProvider]), switches to 新对话 and fills the composer with
// [mergeIntoDraft]. Nothing is sent: the person reads it and adds a question.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../links/share_intake.dart';
import 'attachments.dart';
import 'connection_state.dart';
import 'draft_store.dart';
import 'hosts_state.dart';

/// Longest shared text put in the composer as text; longer text goes in as a
/// `.txt` attachment (or is cut, where files can't be sent).
const maxComposerShareChars = 20000;

/// Name of the attachment a long shared text becomes.
String get sharedTextFileName => appL10n.fileSharedText;

/// One fill of the new-chat composer.
class ComposeRequest {
  const ComposeRequest({
    this.text = '',
    this.attachments = const [],
    this.problems = const [],
    this.voice = false,
    this.note,
  });

  /// 新对话 from the launcher or the tile: an empty composer, focused — or
  /// listening, with [voice].
  const ComposeRequest.newChat({this.voice = false})
    : text = '',
      attachments = const [],
      problems = const [],
      note = null;

  final String text;
  final List<DraftAttachment> attachments;

  /// What didn't come through, one short line each; the first is shown.
  final List<String> problems;

  /// One line shown above the composer once it is filled, when nothing went
  /// wrong (「问 AI」 on a host without the guide).
  final String? note;

  /// Start dictation instead of showing the keyboard.
  final bool voice;

  /// Imports native cache paths into independently owned drafts, then consumes
  /// the native share slots. OHOS leases keep bounded memory-backed bytes;
  /// other platforms spool ordinary files to disk and retain inline images.
  /// [heldBytes]/[maxBytes] constrain retained heap bytes; the web bridge also
  /// checks its own bounded base64 carrier before reading ordinary files.
  static Future<ComposeRequest> fromShare(
    IncomingShare share, {
    Future<Uint8List> Function(String path)? read,
    int heldBytes = 0,
    int maxBytes = maxMessageBytes,
  }) async {
    try {
      final attachments = <DraftAttachment>[];
      final problems = [for (final s in share.skipped) skippedText(s)];
      var used = heldBytes;
      for (final file in share.files) {
        if (attachments.length >= maxAttachments) {
          problems.add(appL10n.chatAttachmentLimit(maxAttachments));
          if (read == null && share.consumption == null) _discard(file.path);
          continue;
        }
        DraftAttachment? attachment;
        try {
          // A system share cannot import more files into a draft with no heap
          // headroom; even its streaming path probes the file for inline images.
          // This is not a size cap on a disk-backed file with headroom available.
          if (used >= maxBytes) {
            problems.add(appL10n.stateAttachmentTotalLimit);
            continue;
          }
          // OHOS leases retain their bounded in-memory bytes contract. Reject
          // by metadata before reading, and copy bytes before the native ACK.
          final ownedOhos = share.consumption != null;
          if (ownedOhos && read == null && used + await File(file.path).length() > maxBytes) {
            problems.add(appL10n.stateAttachmentTotalLimit);
            continue;
          }
          // Other platforms copy to an owned spool before deleting native slots.
          attachment = read != null
              ? DraftAttachment.sniff(file.name, await read(file.path))
              : ownedOhos
              ? DraftAttachment.sniff(file.name, await File(file.path).readAsBytes())
              : await DraftAttachment.fromStream(file.name, File(file.path).openRead());
          final problem = attachmentProblem(attachment) ?? attachmentBudgetProblem(used, attachment, limit: maxBytes);
          if (problem != null) {
            problems.add(problem);
            await attachment.dispose();
          } else {
            attachments.add(attachment);
            used += attachment.memoryBytes;
          }
        } on FormatException catch (error) {
          problems.add(error.message);
          await attachment?.dispose();
        } catch (_) {
          problems.add(appL10n.stateShareReadFailed(file.name));
          await attachment?.dispose();
        } finally {
          if (read == null && share.consumption == null) _discard(file.path);
        }
      }
      return ComposeRequest(text: share.composedText, attachments: attachments, problems: problems);
    } finally {
      final consumption = share.consumption;
      if (consumption != null) unawaited(consumption.finish());
    }
  }

  /// Deletes a share's cached copies unread, when nothing will take them.
  static void discardShare(IncomingShare share) {
    final consumption = share.consumption;
    if (consumption != null) {
      unawaited(consumption.finish());
      return;
    }
    for (final file in share.files) {
      _discard(file.path);
    }
  }

  /// A file opened with the app (not a share code), already in the cache.
  static Future<ComposeRequest> fromFile(
    String path, {
    Future<Uint8List> Function(String path)? read,
    int heldBytes = 0,
    int maxBytes = maxMessageBytes,
  }) async {
    final name = path.split('/').last;
    DraftAttachment? attachment;
    try {
      attachment = read == null
          ? await DraftAttachment.fromStream(name, File(path).openRead())
          : DraftAttachment.sniff(name, await read(path));
      final problem = attachmentProblem(attachment) ?? attachmentBudgetProblem(heldBytes, attachment, limit: maxBytes);
      if (problem != null) await attachment.dispose();
      return problem == null ? ComposeRequest(attachments: [attachment]) : ComposeRequest(problems: [problem]);
    } on FormatException catch (error) {
      await attachment?.dispose();
      return ComposeRequest(problems: [error.message]);
    } catch (_) {
      await attachment?.dispose();
      return ComposeRequest(problems: [appL10n.stateShareReadFailed(name)]);
    }
  }

  static void _discard(String path) {
    try {
      final file = File(path);
      final slot = file.parent;
      file.deleteSync();
      if (slot.listSync().isEmpty) slot.deleteSync();
    } catch (_) {
      // Pruned by the native side on the next share anyway.
    }
  }
}

/// One line for a shared item that didn't come through.
String skippedText(SkippedShare skipped) {
  final name = skipped.name;
  return switch (skipped.reason) {
    ShareSkipReason.tooMany => appL10n.stateShareAttachmentLimit(maxAttachments),
    ShareSkipReason.tooLarge =>
      name == null ? appL10n.stateShareFileTooLarge : appL10n.stateShareNamedFileTooLarge(name),
    ShareSkipReason.unreadable => name == null ? appL10n.stateShareFileUnreadable : appL10n.stateShareReadFailed(name),
  };
}

/// Fills for the new-chat composer, oldest first.
class ComposeInbox extends Notifier<List<ComposeRequest>> {
  @override
  List<ComposeRequest> build() => const [];

  void push(ComposeRequest request) => state = List.unmodifiable([...state, request]);

  /// The oldest fill, removed from the queue; null when there is none.
  ComposeRequest? take() {
    if (state.isEmpty) return null;
    final first = state.first;
    state = List.unmodifiable(state.skip(1));
    return first;
  }
}

final composeInboxProvider = NotifierProvider<ComposeInbox, List<ComposeRequest>>(ComposeInbox.new);

/// The next fill once the composer can take it: the saved drafts are in, so
/// their arrival can't overwrite what was put there.
final readyComposeProvider = Provider<ComposeRequest?>((ref) {
  final loaded = ref.watch(draftStoreProvider.select((s) => s.loaded));
  if (!loaded) return null;
  return ref.watch(composeInboxProvider).firstOrNull;
});

/// The active host can stage attachments or publish into its workspace.
/// Remote workspace uploads require a capability from the live connection.
bool canStageFiles(HostConnection? connection, HostRef host) =>
    connection?.client.supportsFileUpload ?? host.kind != HostKind.relay;

/// The composer after a fill.
class MergedDraft {
  const MergedDraft({required this.text, required this.attachments, this.problem});

  final String text;
  final List<DraftAttachment> attachments;

  /// The first thing that didn't come through, for a toast.
  final String? problem;
}

/// [request] added to what the new-chat composer already holds: the shared
/// text below the draft's, attachments after its own, up to the limits.
MergedDraft mergeIntoDraft({
  required String text,
  required List<DraftAttachment> attachments,
  required ComposeRequest request,
  required bool filesAllowed,
}) {
  final problems = [...request.problems];
  var incoming = request.attachments;
  if (!filesAllowed && incoming.any((a) => !a.isImage)) {
    incoming = [
      for (final a in incoming)
        if (a.isImage) a,
    ];
    problems.add(appL10n.stateShareImagesOnly);
  }

  // The tray keeps every attachment's bytes until send; do not let shares pile
  // one message past its byte budget.
  var held = totalAttachmentBytes(attachments);
  final budgeted = <DraftAttachment>[];
  for (final a in incoming) {
    final over = attachmentBudgetProblem(held, a);
    if (over != null) {
      problems.add(over);
      continue;
    }
    held += a.memoryBytes;
    budgeted.add(a);
  }
  incoming = budgeted;

  var shared = request.text.trim();
  if (shared.length > maxComposerShareChars) {
    if (filesAllowed && attachments.length + incoming.length < maxAttachments) {
      final textFile = DraftAttachment.sniff(sharedTextFileName, Uint8List.fromList(utf8.encode(shared)));
      if (attachmentBudgetProblem(held, textFile) == null) {
        incoming = [textFile, ...incoming];
        held += textFile.size;
        shared = '';
      } else {
        shared = _cut(shared, maxComposerShareChars);
        problems.add(appL10n.stateShareTextTruncated(maxComposerShareChars));
      }
    } else {
      shared = _cut(shared, maxComposerShareChars);
      problems.add(appL10n.stateShareTextTruncated(maxComposerShareChars));
    }
  }

  final room = maxAttachments - attachments.length;
  final added = incoming.take(room < 0 ? 0 : room).toList();
  if (added.length < incoming.length) {
    problems.add(appL10n.stateShareAttachmentLimit(maxAttachments));
  }

  final kept = text.trimRight();
  final nextText = kept.isEmpty
      ? shared
      : shared.isEmpty
      ? text
      : '$kept\n\n$shared';
  return MergedDraft(
    text: nextText,
    attachments: added.isEmpty ? attachments : [...attachments, ...added],
    problem: problems.firstOrNull,
  );
}

/// The first [max] UTF-16 units of [text], never ending inside a surrogate
/// pair.
String _cut(String text, int max) {
  var end = max;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end--;
  return text.substring(0, end);
}
