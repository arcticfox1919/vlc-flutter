import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vlc_flutter/core/native_platform.dart';
import 'package:vlc_flutter/core/vlc_player_api.g.dart';
import 'package:vlc_flutter/src/player.dart' show VlcNativeEventType;
import 'package:vlc_flutter/vlc_flutter.dart';

class _Api extends VLCPlayerApi {
  final requests = <(bool, String)>[];
  final sizes = <(int, int)>[];
  final submitted = Completer<void>();
  bool accept = true;
  bool respond = true;
  int volume = 67;
  int delay = 0;
  String? output;
  Map<String, dynamic>? source;

  @override
  Future<int> create(List<String> options) async => 24;
  @override
  Future<void> dispose(int vid) async {}

  @override
  Future<bool> setRecording(
    bool enabled,
    String directory,
    int textureId,
  ) async {
    requests.add((enabled, directory));
    if (!submitted.isCompleted) submitted.complete();
    if (accept && respond) {
      dispatchPlayerEvent(
        textureId,
        PlayerEvent(
          type: VlcNativeEventType.recordChanged,
          recording: enabled,
          recordPath: enabled ? null : output,
        ),
      );
    }
    return accept;
  }

  @override
  Future<void> setDefaultBufferSize(
    int width,
    int height,
    int textureId,
  ) async {
    sizes.add((width, height));
  }

  @override
  Future<String> tracks(int kind, int textureId) async =>
      '[{"id":"video/2","selected":true,"width":1920,"height":1080,"fpsNum":30000,"fpsDen":1001}]';
  @override
  Future<int> getVolume(int textureId) async => volume;
  @override
  Future<int> setVolume(int volume, int textureId) async {
    this.volume = volume;
    return 0;
  }

  @override
  Future<bool> setSubtitleDelay(int delay, int textureId) async {
    this.delay = delay;
    return true;
  }

  @override
  Future<void> openMedia(
    String sourceJson,
    bool autoplay,
    int textureId,
  ) async {
    source = jsonDecode(sourceJson) as Map<String, dynamic>;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VlcPlayerController controller;
  late _Api api;
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('vlc_record_test_');
    api = _Api();
    controller = VlcPlayerController(api: api);
    await controller.textureId;
  });
  tearDown(() async {
    await controller.close();
    await directory.delete(recursive: true);
  });

  test(
    'recording waits for events, verifies output and coalesces resizes',
    () async {
      final states = <VlcRecordingState>[];
      final sub = controller.onRecordingChanged.listen(states.add);
      await controller.startRecording(directory.path);
      expect(controller.isRecording, isTrue);
      await controller.setPhysicalBufferSize(700, 400);
      await controller.setPhysicalBufferSize(800, 500);
      expect(api.sizes, isEmpty);
      await expectLater(
        controller.startRecording(directory.path),
        throwsStateError,
      );
      await expectLater(
        controller.play(uri: 'rtsp://localhost/test'),
        throwsStateError,
      );
      api.output = (await File(
        '${directory.path}/out.ts',
      ).writeAsBytes([1, 2, 3])).path;
      expect(await controller.stopRecording(), api.output);
      await Future<void>.delayed(Duration.zero);
      expect(api.sizes, [(800, 500)]);
      expect(api.requests, [(true, directory.path), (false, '')]);
      expect(states, [
        VlcRecordingState.starting,
        VlcRecordingState.recording,
        VlcRecordingState.stopping,
        VlcRecordingState.completed,
      ]);
      await sub.cancel();
    },
  );

  test('empty and missing paths never invoke native recording', () async {
    await expectLater(controller.startRecording(''), throwsArgumentError);
    await expectLater(
      controller.startRecording('${directory.path}/missing'),
      throwsA(isA<FileSystemException>()),
    );
    expect(api.requests, isEmpty);
  });

  test('native rejection fails even if a request was sent', () async {
    api.accept = false;
    await expectLater(
      controller.startRecording(directory.path),
      throwsStateError,
    );
    expect(controller.recordingState, VlcRecordingState.failed);
  });

  test('missing recording event times out and sends cleanup', () async {
    api.respond = false;
    await expectLater(
      controller.startRecording(
        directory.path,
        timeout: const Duration(milliseconds: 250),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(api.requests.last, (false, ''));
    expect(controller.recordingState, VlcRecordingState.failed);
  });

  test('empty output is not a completed recording', () async {
    await controller.startRecording(directory.path);
    api.output = (await File('${directory.path}/empty.ts').create()).path;
    await expectLater(
      controller.stopRecording(),
      throwsA(isA<FileSystemException>()),
    );
    expect(controller.lastRecordingPath, isNull);
    expect(controller.recordingState, VlcRecordingState.failed);
  });

  test('playback failure interrupts recording', () async {
    await controller.startRecording(directory.path);
    dispatchPlayerEvent(
      24,
      PlayerEvent(type: VlcNativeEventType.encounteredError, error: 'offline'),
    );
    expect(controller.recordingState, VlcRecordingState.failed);
    expect(controller.value.state, VlcPlayerState.error);
  });

  test('close cancels outstanding confirmation', () async {
    api.respond = false;
    final pending = expectLater(
      controller.startRecording(directory.path),
      throwsStateError,
    );
    await api.submitted.future;
    await controller.close();
    await pending;
    await expectLater(controller.getVideoSize(), throwsStateError);
  });

  test('render size event and video track size are distinct', () async {
    final event = controller.onEvent.first;
    dispatchPlayerEvent(
      24,
      PlayerEvent(type: 0x200, videoWidth: 800, videoHeight: 450),
    );
    expect((await event).videoWidth, 800);
    expect((await event).type, VlcEventType.videoSizeChanged);
    final track = (await controller.getTracks(VlcTrackType.video)).single;
    expect(track.frameRate, closeTo(29.97, .001));
    expect((await controller.getVideoSize())!.width, 1920);
  });

  test('mute restores volume and signed delay uses microseconds', () async {
    await controller.setMuted(true);
    await controller.setMuted(true);
    expect(await controller.isMuted(), isTrue);
    await controller.setMuted(false);
    expect(api.volume, 67);
    await controller.setSubtitleDelay(const Duration(milliseconds: -135));
    expect(api.delay, -135000);
  });

  test(
    'invalid inputs and excessive allocations fail before native calls',
    () async {
      await expectLater(
        controller.setPhysicalBufferSize(16384, 16384),
        throwsArgumentError,
      );
      await expectLater(
        controller.setPosition(double.nan),
        throwsArgumentError,
      );
      await expectLater(
        controller.setRate(double.infinity),
        throwsArgumentError,
      );
      await expectLater(controller.setTime(-1), throwsRangeError);
      await expectLater(
        controller.play(path: 'file\x00.mp4'),
        throwsArgumentError,
      );
      await expectLater(
        controller.selectTracks(VlcTrackType.audio, ['a', 'b']),
        throwsArgumentError,
      );
      await controller.openMedia(
        uri: 'rtsp://localhost/live',
        options: [':network-caching=750'],
      );
      expect(api.source!['options'], [':network-caching=750']);
    },
  );

  test('low disk interrupts recording without failing playback', () async {
    dispatchPlayerEvent(24, PlayerEvent(type: VlcNativeEventType.playing));
    await controller.startRecording(directory.path);
    dispatchPlayerEvent(
      24,
      PlayerEvent(type: 0x201, error: 'Storage unavailable'),
    );
    expect(controller.recordingState, VlcRecordingState.failed);
    expect(controller.recordingError, isA<StateError>());
    expect(controller.value.state, VlcPlayerState.playing);
  });

  test('late recording output outside the target folder is rejected', () async {
    final target = await Directory('${directory.path}/target').create();
    await controller.startRecording(target.path);
    api.output = (await File(
      '${directory.path}/wrong.ts',
    ).writeAsBytes([1])).path;
    await expectLater(
      controller.stopRecording(),
      throwsA(isA<FileSystemException>()),
    );
    expect(controller.lastRecordingPath, isNull);
  });
}
