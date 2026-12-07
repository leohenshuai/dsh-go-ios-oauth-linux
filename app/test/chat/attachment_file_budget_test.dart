import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';


const _mib = 1024 * 1024;
const _png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

Iterable<Uint8List> _megabytes(int count) sync* {
  final chunk = Uint8List(_mib);
  for (var i = 0; i < count; i++) {
    yield chunk;
  }
}

final class _File extends PlatformFile {
  _File(this.name, this.chunks, {this.reportedLength, this.failure});

  @override
  final String name;
  final Iterable<Uint8List> chunks;
  final int? reportedLength;
  final Exception? failure;
  int streams = 0;
  int wholeReads = 0;
  int emitted = 0;
  int consumed = 0;
  bool closed = false;

  @override
  Uri get uri => Uri.parse('memory:$name');
  @override
  Never get xFile => throw UnsupportedError('Use the picker byte stream');
  @override
  int? lengthSync() => reportedLength;
  @override
  Future<int?> length() => throw StateError('Do not read a file just to learn its length');
  @override
  Future<Uint8List> readAsBytes() async {
    wholeReads++;
    throw StateError('Whole-file reads bypass the budget');
  }

  @override
  Stream<Uint8List> readAsByteStream() async* {
    streams++;
    try {
      for (final chunk in chunks) {
        emitted++;
        consumed += chunk.length;
        yield chunk;
      }
      if (failure case final error?) throw error;
    } finally {
      closed = true;
    }
  }
}

class _Picker extends FilePickerPlatform {
  List<PlatformFile> selected = [];
  Exception? failure;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (failure case final error?) throw error;
    return selected;
  }
}

_File _small(String name) => _File(name, [
  Uint8List.fromList([1, 2, 3]),
], reportedLength: 3);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const device = DeviceAttachmentPicker();
  late FilePickerPlatform original;
  late _Picker picker;
  setUp(() {
    original = FilePickerPlatform.instance;
    picker = _Picker();
    FilePickerPlatform.instance = picker;
  });
  tearDown(() => FilePickerPlatform.instance = original);

  Future<void> release(PickedAttachments result) async {
    for (final attachment in result.attachments) { await attachment.dispose(); }
  }

  test('ordinary >200 MiB file is disk-backed, including stale metadata', () async {
    for (final reported in <int?>[null, 0, 1, 500 * _mib]) {
      final file = _File('export.zip', _megabytes(201), reportedLength: reported);
      picker.selected = [file];
      final result = await device.pickFiles(heldBytes: maxMessageBytes);
      try {
        expect(result.problem, isNull);
        final attachment = result.attachments.single;
        expect(attachment.size, 201 * _mib);
        expect(attachment.memoryBytes, 0);
        expect(totalAttachmentBytes(result.attachments), 0);
        expect(attachment.isImage, isFalse);
        expect(() => attachment.bytes, throwsStateError);
        expect(await attachment.openRead().fold<int>(0, (n, b) => n + b.length), 201 * _mib);
        expect(file.wholeReads, 0);
        expect(file.closed, isTrue);
      } finally { await release(result); }
    }
  });

  test('ordinary multi-file disk size does not consume heap budget', () async {
    picker.selected = [for (var i = 0; i < 3; i++) _File('part$i', _megabytes(150))];
    final result = await device.pickFiles(heldBytes: maxMessageBytes);
    try {
      expect(result.attachments, hasLength(3));
      expect(result.problem, isNull);
    } finally { await release(result); }
  });

  test('small ordinary file preserves exact bytes through its stream', () async {
    picker.selected = [_small('notes.txt')];
    final result = await device.pickFiles();
    try {
      expect(await result.attachments.single.readBounded(3), [1, 2, 3]);
      await expectLater(result.attachments.single.readBounded(2), throwsStateError);
      await result.attachments.single.dispose();
      await expectLater(result.attachments.single.openRead().drain<void>(), throwsA(isA<FileSystemException>()));
    } finally { await release(result); }
  });

  test('misleading image name uses signature and still enforces 20 MiB', () async {
    final file = _File('image.bin', [
      Uint8List.fromList(_png.take(3).toList()),
      Uint8List.fromList(_png.skip(3).toList()),
      ..._megabytes(21),
    ]);
    picker.selected = [file];
    final result = await device.pickFiles();
    expect(result.attachments, isEmpty);
    expect(result.problem, appL10n.stateAttachmentImageLimit(file.name));
    expect(file.closed, isTrue);
    expect(file.consumed, maxImageBytes + _png.length);
  });

  test('inline image at exactly 20 MiB remains accepted', () async {
    picker.selected = [_File('image', [Uint8List.fromList(_png), Uint8List(maxImageBytes - _png.length)])];
    final result = await device.pickFiles();
    expect(result.problem, isNull);
    expect(result.attachments.single.bytes.length, maxImageBytes);
    expect(result.attachments.single.mediaType, 'image/png');
  });

  test('failed read removes partial spool and keeps later selections', () async {
    Set<String> spools() => Directory.systemTemp.listSync().whereType<Directory>()
        .where((d) => d.path.split('/').last.startsWith('dsh-attachment-')).map((d) => d.path).toSet();
    final before = spools();
    final bad = _File('bad', [Uint8List(64 * 1024)], failure: const FileSystemException('interrupted'));
    picker.selected = [bad];
    final result = await device.pickFiles();
    expect(result.attachments, isEmpty);
    expect(result.problem, appL10n.stateShareReadFailed('bad'));
    expect(spools().difference(before), isEmpty);
    expect(bad.closed, isTrue);
  });

  test('count remains nine; refused tail is never opened', () async {
    final extra = _small('extra');
    picker.selected = [for (var i = 0; i < 9; i++) _small('$i'), extra];
    final result = await device.pickFiles();
    try {
      expect(result.attachments, hasLength(9));
      expect(result.problem, appL10n.chatAttachmentLimit(9));
      expect(extra.streams, 0);
    } finally { await release(result); }
  });

  test('empty picks retain feedback and picker cancellation is silent', () async {
    picker.selected = [_File('empty', const [])];
    expect((await device.pickFiles()).problem, appL10n.stateAttachmentEmpty('empty'));
    picker.selected = [];
    expect((await device.pickFiles()).problem, isNull);
  });
}
