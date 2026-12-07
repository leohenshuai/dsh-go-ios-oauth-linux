import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  test('HTTP upload streams more than 200 MiB to a counting server', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final connection = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'));
    addTearDown(() async { connection.close(); await server.close(force: true); });
    const length = 201 * 1024 * 1024 + 1;
    var received = 0;
    final done = Completer<void>();
    server.listen((request) async {
      try {
        expect(request.contentLength, length);
        expect(request.headers.contentType?.mimeType, 'application/octet-stream');
        await for (final chunk in request) { received += chunk.length; }
        request.response.write('{}');
        await request.response.close();
        done.complete();
      } catch (e, st) { done.completeError(e, st); }
    });
    Stream<List<int>> source() async* {
      final chunk = Uint8List(64 * 1024);
      for (var sent = 0; sent < length;) {
        final count = length - sent < chunk.length ? length - sent : chunk.length;
        yield count == chunk.length ? chunk : Uint8List.sublistView(chunk, 0, count);
        sent += count;
      }
    }
    final response = await connection.postByteStream('/upload', source(), length: length);
    await done.future;
    expect(response.statusCode, 200);
    expect(received, length);
  });

  test('already cancelled stream is never listened to', () async {
    final connection = DshConnection(Uri.parse('http://127.0.0.1:1'));
    addTearDown(connection.close);
    var opened = false;
    Stream<List<int>> source() async* { opened = true; yield [1]; }
    final abort = DshHttpAbort()..abort();
    await expectLater(connection.postByteStream('/upload', source(), length: 1, abort: abort),
      throwsA(isA<DshClosedException>()));
    expect(opened, isFalse);
  });
}
