import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vlc_flutter/core/vlc_player_api.g.dart';
import 'package:vlc_flutter/core/native_platform.dart';
import 'package:vlc_flutter/src/player.dart' show VlcNativeEventType;
import 'package:vlc_flutter/vlc_flutter.dart';

class FakeApi extends VLCPlayerApi {
  final creation = Completer<int>();
  final disposed = <int>[];
  final buffers = <(int, int, int)>[];
  final scales = <(int, int)>[];

  @override
  Future<int> create(List<String> options) => creation.future;
  @override
  Future<void> dispose(int vid) async {
    disposed.add(vid);
  }

  @override
  Future<void> setDefaultBufferSize(
    int width,
    int height,
    int textureId,
  ) async {
    buffers.add((width, height, textureId));
  }

  @override
  Future<void> setVideoScale(int value, int textureId) async {
    scales.add((value, textureId));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'dispose waits for in-flight creation and releases the actual handle once',
    () async {
      final api = FakeApi();
      final controller = VlcPlayerController(api: api);
      final close = controller.close();
      expect(api.disposed, isEmpty);
      api.creation.complete(73);
      await close;
      await controller.close();
      expect(api.disposed, [73]);
    },
  );

  test('creation failure is observable and close still finishes', () async {
    final api = FakeApi();
    final controller = VlcPlayerController(api: api);
    final failure = expectLater(controller.textureId, throwsStateError);
    api.creation.completeError(StateError('native initialization failed'));
    await failure;
    expect(controller.value.state, VlcPlayerState.error);
    expect(controller.value.error, contains('initialization failed'));
    await controller.close();
    expect(api.disposed, isEmpty);
  });

  test('scale uses the value and handle in their declared order', () async {
    final api = FakeApi()..creation.complete(89);
    final controller = VlcPlayerController(api: api);
    await controller.setVideoScale(VlcScaleType.ratio16x9);
    expect(api.scales, [(3, 89)]);
    await controller.close();
  });

  test(
    'physical buffer sizes are deduplicated and disposed calls are ignored',
    () async {
      final api = FakeApi()..creation.complete(31);
      final controller = VlcPlayerController(api: api);
      await controller.setBufferSize(101, 53, devicePixelRatio: 2.5);
      await controller.setPhysicalBufferSize(253, 133);
      expect(api.buffers, [(253, 133, 31)]);
      await controller.close();
      await controller.setPhysicalBufferSize(400, 300);
      expect(api.buffers, hasLength(1));
    },
  );

  test(
    'unknown native events do not crash and equal states compare equal',
    () async {
      final api = FakeApi()..creation.complete(52);
      final controller = VlcPlayerController(api: api);
      addTearDown(controller.close);
      final id = await controller.textureId;
      final event = controller.onEvent.first;
      dispatchPlayerEvent(id, PlayerEvent(type: 0x7fffffff));
      expect((await event).type, VlcEventType.unknown);
      expect(
        const VlcPlayerValue(state: VlcPlayerState.playing),
        const VlcPlayerValue(state: VlcPlayerState.playing),
      );
    },
  );

  test(
    'buffering completion restores playback state and late events are ignored',
    () async {
      final api = FakeApi()..creation.complete(52);
      final controller = VlcPlayerController(api: api);
      await controller.textureId;
      var changes = 0;
      controller.addListener(() {
        changes++;
      });
      dispatchPlayerEvent(52, PlayerEvent(type: VlcNativeEventType.playing));
      dispatchPlayerEvent(52, PlayerEvent(type: VlcNativeEventType.playing));
      expect(changes, 1);
      dispatchPlayerEvent(
        52,
        PlayerEvent(type: VlcNativeEventType.buffering, buffering: 25),
      );
      expect(controller.value.state, VlcPlayerState.buffering);
      dispatchPlayerEvent(
        52,
        PlayerEvent(type: VlcNativeEventType.buffering, buffering: 100),
      );
      expect(controller.value.state, VlcPlayerState.playing);
      await controller.close();
      dispatchPlayerEvent(
        52,
        PlayerEvent(type: VlcNativeEventType.encounteredError, error: 'late'),
      );
      expect(controller.value.state, VlcPlayerState.playing);
    },
  );

  test('paused Dart subscribers do not delay native teardown', () async {
    final api = FakeApi()..creation.complete(41);
    final controller = VlcPlayerController(api: api);
    final subscription = controller.onEvent.listen((_) {})..pause();
    await controller.close();
    expect(api.disposed, [41]);
    subscription.resume();
    await subscription.cancel();
  });

  testWidgets('widget displays a texture created after its first frame', (
    tester,
  ) async {
    final api = FakeApi();
    final controller = VlcPlayerController(api: api);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 100,
          height: 100,
          child: VlcPlayerView(controller: controller),
        ),
      ),
    );
    expect(find.byType(Texture), findsNothing);
    api.creation.complete(61);
    await controller.textureId;
    await tester.pumpAndSettle();
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 61);
    await tester.pumpWidget(const SizedBox());
    await controller.close();
  });

  testWidgets(
    'widget rounds before resizing and follows a replacement controller',
    (tester) async {
      final firstApi = FakeApi()..creation.complete(7);
      final secondApi = FakeApi()..creation.complete(8);
      final first = VlcPlayerController(api: firstApi);
      final second = VlcPlayerController(api: secondApi);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetDevicePixelRatio);
      Widget view(VlcPlayerController c) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 101.4,
            height: 53.4,
            child: VlcPlayerView(controller: c),
          ),
        ),
      );
      await tester.pumpWidget(view(first));
      await tester.pump();
      expect(firstApi.buffers, [(254, 134, 7)]);
      await tester.pumpWidget(view(first));
      await tester.pump();
      expect(firstApi.buffers, hasLength(1));
      await tester.pumpWidget(view(second));
      await tester.pump();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 8);
      expect(secondApi.buffers, [(254, 134, 8)]);
      await tester.pumpWidget(const SizedBox());
      await first.close();
      await second.close();
    },
  );
}
