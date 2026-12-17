import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vlc_flutter/core/native_platform.dart';
import 'package:vlc_flutter/core/vlc_player_api.g.dart';
import 'package:vlc_flutter/src/player.dart' show VlcNativeEventType;
import 'package:vlc_flutter/vlc_flutter.dart';

class _Bundle extends CachingAssetBundle {
  final started = Completer<void>();
  final data = Completer<ByteData>();
  int calls = 0;

  @override
  Future<ByteData> load(String key) {
    if (calls++ == 0) started.complete();
    return data.future;
  }
}

class _Api extends VLCPlayerApi {
  final sources = <(String, String)>[];
  int polls = 0;
  final started = Completer<void>();
  final time = Completer<int>();

  @override
  Future<int> create(List<String> options) async => 812;
  @override
  Future<void> dispose(int vid) async {}
  @override
  Future<void> play(String uri, String path, int textureId) async {
    sources.add((uri, path));
  }

  @override
  Future<int> getTime(int textureId) {
    if (polls++ == 0) started.complete();
    return time.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('media sources', () {
    late _Api api;
    late VlcPlayerController player;
    setUp(() async {
      api = _Api();
      player = VlcPlayerController(api: api);
      await player.textureId;
    });
    tearDown(() => player.close());

    test(
      'asset cache preserves the SDP suffix and byte range, then removes files',
      () async {
        final bundle = _Bundle();
        bundle.data.complete(
          ByteData.view(Uint8List.fromList([1, 2, 3, 4]).buffer, 1, 2),
        );
        await player.playAsset('assets/../demo.sdp', bundle: bundle);
        final file = File(api.sources.single.$2);
        expect(file.path, endsWith('/media.sdp'));
        expect(await file.readAsBytes(), [2, 3]);
        await player.playAsset('assets/../demo.sdp', bundle: bundle);
        expect(bundle.calls, 1);
        await player.close();
        expect(await file.parent.exists(), isFalse);
      },
    );

    test('a late asset does not replace a newer source', () async {
      final bundle = _Bundle();
      final pending = player.playAsset('old.mp4', bundle: bundle);
      await bundle.started.future;
      await player.play(path: '/local.mp4');
      bundle.data.complete(ByteData(3));
      await pending;
      expect(api.sources, [('', '/local.mp4')]);
    });

    test('close does not block on unresolved asset reads', () async {
      final bundle = _Bundle();
      final pending = player.playAsset('pending.mp4', bundle: bundle);
      await bundle.started.future;
      await player.close().timeout(const Duration(seconds: 2));
      bundle.data.complete(ByteData(2));
      await expectLater(pending, throwsStateError);
      expect(api.sources, isEmpty);
    });

    test(
      'RTMPS uses a scoped loopback listener and preserves the stream path',
      () async {
        await player.play(uri: 'rtmps://example.com:1936/live/abc?key=1%202');
        final local = Uri.parse(api.sources.single.$1);
        expect(local.scheme, 'rtmp');
        expect(local.host, '127.0.0.1');
        expect(local.path, '/live/abc');
        expect(local.query, 'key=1%202');
        await player.play(uri: 'https://example.com/file.mp4');
        await expectLater(
          Socket.connect(local.host, local.port),
          throwsA(isA<SocketException>()),
        );
        await expectLater(
          player.play(uri: 'rtmps:///missing'),
          throwsArgumentError,
        );
      },
    );
  });
  test('pause discards a pending clock read and cancels polling', () async {
    final api = _Api();
    final player = VlcPlayerController(api: api);
    addTearDown(player.close);
    await player.textureId;
    final times = <int?>[];
    final sub = player.onEvent.listen((event) {
      if (event.timeChanged != null) times.add(event.timeChanged);
    });
    addTearDown(sub.cancel);
    dispatchPlayerEvent(812, PlayerEvent(type: VlcNativeEventType.playing));
    dispatchPlayerEvent(
      812,
      PlayerEvent(type: VlcNativeEventType.timeChanged, time: 200),
    );
    await api.started.future.timeout(const Duration(seconds: 2));
    dispatchPlayerEvent(812, PlayerEvent(type: VlcNativeEventType.paused));
    api.time.complete(650);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(times, [200]);
    expect(api.polls, 1);
  });
}
