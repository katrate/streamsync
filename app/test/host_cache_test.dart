// The local room's host proxy must download each track from YouTube exactly
// once and then serve every client (and every Range) from memory.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/host_server.dart';
import 'package:streamsync_app/services/youtube_service.dart';

class _FakeYouTube extends YouTubeService {
  _FakeYouTube(this.origin);
  final String origin;
  int resolveCalls = 0;

  @override
  Future<String> resolveAudioUrl(String videoId, {bool preferAac = false}) async {
    resolveCalls++;
    return '$origin/$videoId';
  }
}

class _Result {
  _Result(this.status, this.contentRange, this.body);
  final int status;
  final String? contentRange;
  final Uint8List body;
}

void main() {
  late HttpServer upstream;
  late Uint8List payload;
  late int upstreamRequests;
  late HostServer host;
  late _FakeYouTube fake;
  late int port;

  setUp(() async {
    payload = Uint8List.fromList(
      List<int>.generate(300000, (i) => (i * 31 + 7) % 256),
    );
    upstreamRequests = 0;
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((req) async {
      upstreamRequests++;
      final total = payload.length;
      var start = 0;
      var end = total - 1;
      var partial = false;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
        if (m != null) {
          partial = true;
          if (m.group(1)!.isNotEmpty) start = int.parse(m.group(1)!);
          if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
        }
      }
      if (start >= total || start > end) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$total',
        );
        await req.response.close();
        return;
      }
      end = min(end, total - 1);
      req.response.statusCode = partial
          ? HttpStatus.partialContent
          : HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (partial) {
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$total',
        );
      }
      req.response.headers.set(
        HttpHeaders.contentLengthHeader,
        '${end - start + 1}',
      );
      req.response.add(payload.sublist(start, end + 1));
      await req.response.close();
    });

    fake = _FakeYouTube('http://127.0.0.1:${upstream.port}');
    host = HostServer();
    await host.start(hostClientId: 'testhost123', youtubeService: fake);
    port = host.port;
  });

  tearDown(() async {
    await host.stop();
    await upstream.close(force: true);
    fake.dispose();
  });

  Future<_Result> fetch(String path, {String? range}) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
      if (range != null) {
        req.headers.set(HttpHeaders.rangeHeader, range);
      }
      final res = await req.close();
      final builder = BytesBuilder();
      await for (final chunk in res) {
        builder.add(chunk);
      }
      return _Result(
        res.statusCode,
        res.headers.value(HttpHeaders.contentRangeHeader),
        builder.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }

  test('downloads a track once and serves every range from memory', () async {
    final path = '/api/stream/videoidAAAA';

    final full = await fetch(path);
    expect(full.status, HttpStatus.ok);
    expect(full.body, payload, reason: 'full body must match upstream');
    expect(fake.resolveCalls, 1);
    expect(upstreamRequests, 1);

    final part = await fetch(path, range: 'bytes=100-199');
    expect(part.status, HttpStatus.partialContent);
    expect(part.contentRange, 'bytes 100-199/${payload.length}');
    expect(part.body, payload.sublist(100, 200));

    // What WinRT/just_audio sends: bytes=0-
    final open = await fetch(path, range: 'bytes=0-');
    expect(open.status, HttpStatus.partialContent);
    expect(open.contentRange, 'bytes 0-${payload.length - 1}/${payload.length}');
    expect(open.body, payload);

    final beyond = await fetch(path, range: 'bytes=${payload.length + 5}-');
    expect(beyond.status, HttpStatus.requestedRangeNotSatisfiable);

    expect(
      upstreamRequests,
      1,
      reason: 'the host must not re-download for later clients',
    );
    expect(fake.resolveCalls, 1, reason: 'YouTube resolved exactly once');
  });

  test('concurrent clients share one download', () async {
    final path = '/api/stream/videoidBBBB';

    final results = await Future.wait([
      fetch(path),
      fetch(path, range: 'bytes=0-'),
      fetch(path, range: 'bytes=1000-1999'),
      fetch(path, range: 'bytes=5000-'),
      fetch(path),
    ]);

    expect(results[0].status, HttpStatus.ok);
    expect(results[0].body, payload);
    expect(results[1].body, payload);
    expect(results[2].status, HttpStatus.partialContent);
    expect(results[2].body, payload.sublist(1000, 2000));
    expect(results[3].status, HttpStatus.partialContent);
    expect(results[3].contentRange, 'bytes 5000-${payload.length - 1}/${payload.length}');
    expect(results[3].body, payload.sublist(5000));
    expect(results[4].body, payload);

    expect(upstreamRequests, 1, reason: 'all five came from one fill');
    expect(fake.resolveCalls, 1);
  });

  test('a new track starts a fresh cache', () async {
    final first = await fetch('/api/stream/videoidAAAA');
    expect(first.status, HttpStatus.ok);
    expect(upstreamRequests, 1);

    final second = await fetch('/api/stream/videoidCCCC');
    expect(second.status, HttpStatus.ok);
    expect(second.body, payload);
    expect(upstreamRequests, 2);
    expect(fake.resolveCalls, 2);
  });
}
