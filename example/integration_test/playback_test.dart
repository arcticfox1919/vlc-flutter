import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vlc_flutter/vlc_flutter.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Native video keeps producing buffers between tester.pump calls. Let the
  // compositor consume them while async controls (including stop) are awaited.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  const stream = String.fromEnvironment('VLC_TEST_RTMPS');
  testWidgets(
    stream.isEmpty
        ? 'direct native calls render, seek, resume and release a local video'
        : 'RTMPS stream produces decoded frames',
    (tester) async {
      final bytes = await rootBundle.load(
        'integration_test/fixtures/sample.mp4',
      );
      final directory = await Directory.systemTemp.createTemp(
        'vlc_flutter_test_',
      );
      final video = await File('${directory.path}/sample.mp4').writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
      final controller = VlcPlayerController();
      addTearDown(() async {
        await controller.close().timeout(const Duration(seconds: 15));
        await directory.delete(recursive: true);
      });
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 320,
              height: 180,
              child: VlcPlayerView(controller: controller),
            ),
          ),
        ),
      );
      final states = <VlcPlayerState>[];
      final recentEvents = <String>[];
      final playing = Completer<VlcPlayerState>();
      final progress = Completer<void>();
      final stateSubscription = controller.onPlayerState.listen((state) {
        states.add(state);
        if (!playing.isCompleted &&
            (state == VlcPlayerState.playing ||
                state == VlcPlayerState.error)) {
          playing.complete(state);
        }
      });
      final eventSubscription = controller.onEvent.listen((event) {
        recentEvents.add(event.toString());
        if (recentEvents.length > 16) recentEvents.removeAt(0);
        if (!progress.isCompleted &&
            event.type == VlcEventType.timeChanged &&
            (event.timeChanged ?? 0) > 500) {
          progress.complete();
        }
      });
      addTearDown(() async {
        await stateSubscription.cancel();
        await eventSubscription.cancel();
      });
      if (stream.isEmpty) {
        await controller.play(path: video.path);
      } else {
        expect(Uri.parse(stream).scheme, 'rtmps');
        await controller.play(uri: stream);
      }
      try {
        expect(
          await playing.future.timeout(const Duration(seconds: 30)),
          VlcPlayerState.playing,
        );
        await progress.future.timeout(const Duration(seconds: 30));
      } catch (error) {
        final nativeState = await controller.getPlayerState().timeout(
          const Duration(seconds: 3),
        );
        final time = await controller.getTime().timeout(
          const Duration(seconds: 3),
        );
        fail(
          'Playback did not become ready: $error; states=$states; native=$nativeState; time=$time; events=$recentEvents',
        );
      }
      await tester.pumpAndSettle();
      expect(find.byType(Texture), findsOneWidget);
      if (Platform.isAndroid) {
        await binding.convertFlutterSurfaceToImage();
        await tester.pump(const Duration(milliseconds: 400));
      }
      final png = await binding.takeScreenshot('vlc-external-texture');
      await expectVideoPixels(png);
      if (stream.isNotEmpty) {
        await controller.stop().timeout(const Duration(seconds: 15));
        return;
      }
      expect(await controller.getLength(), inInclusiveRange(9900, 10100));
      expect(await controller.isSeekable(), isTrue);
      final paused = controller.onPlayerState
          .firstWhere((state) => state == VlcPlayerState.paused)
          .timeout(const Duration(seconds: 10));
      await controller.pause();
      await paused;
      await controller.setTime(1500);
      await controller.setPhysicalBufferSize(480, 270);
      expect(await controller.getPlayerState(), VlcPlayerState.paused);
      expect(await controller.isPlaying(), isFalse);
      await controller.setVideoScale(VlcScaleType.fitScreen);
      expect(await controller.getVideoScale(), VlcScaleType.fitScreen);
      await controller.setVideoScale(VlcScaleType.bestFit);
      final resumed = controller.onPlayerState
          .firstWhere(
            (state) =>
                state == VlcPlayerState.playing ||
                state == VlcPlayerState.error,
          )
          .timeout(const Duration(seconds: 10));
      await controller.play();
      expect(await resumed, VlcPlayerState.playing);
      expect(await controller.isPlaying(), isTrue);
      final progressedAfterResize = controller.onEvent
          .firstWhere(
            (event) =>
                event.type == VlcEventType.timeChanged &&
                (event.timeChanged ?? 0) >= 2300,
          )
          .timeout(const Duration(seconds: 15));
      await controller.setPhysicalBufferSize(640, 360);
      await progressedAfterResize;
      await tester.pump(const Duration(milliseconds: 300));
      if (Platform.isIOS) {
        // A Flutter screenshot alone cannot detect a fixed-size native frame
        // stretched by the compositor.
        expect(await controller.getVideoSize(), const Size(320, 180));
        await expectVideoPixels(
          await controller.takeSnapshot(),
          expectedSize: const Size(640, 360),
        );
      }
      expect(
        await controller.isPlaying(),
        isTrue,
        reason:
            'Playback after resize: states=$states; native=${await controller.getPlayerState()}; time=${await controller.getTime()}; events=$recentEvents',
      );
      final resizedPng = await binding.takeScreenshot(
        'vlc-resized-external-texture',
      );
      await expectVideoPixels(resizedPng);
      expect(
        resizedPng,
        isNot(equals(png)),
        reason: 'Video must keep advancing',
      );
      await controller.stop().timeout(const Duration(seconds: 15));
      await tester.pumpWidget(const SizedBox());
      await controller.close().timeout(const Duration(seconds: 15));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> expectVideoPixels(List<int> png, {Size? expectedSize}) async {
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
  final frame = await codec.getNextFrame();
  final rgba = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  var colored = 0;
  final colors = <int>{};
  final image = frame.image;
  final size = Size(image.width.toDouble(), image.height.toDouble());
  final span = (image.width < image.height ? image.width : image.height) ~/ 4;
  for (var y = image.height ~/ 2 - span; y < image.height ~/ 2 + span; y += 8) {
    for (var x = image.width ~/ 2 - span; x < image.width ~/ 2 + span; x += 8) {
      final offset = (y * image.width + x) * 4;
      colors.add(
        (rgba!.getUint8(offset) >> 3) << 10 |
            (rgba.getUint8(offset + 1) >> 3) << 5 |
            (rgba.getUint8(offset + 2) >> 3),
      );
      final channels = [
        rgba.getUint8(offset),
        rgba.getUint8(offset + 1),
        rgba.getUint8(offset + 2),
      ]..sort();
      if (channels.last > 80 && channels.last - channels.first > 30) {
        colored++;
      }
    }
  }
  image.dispose();
  codec.dispose();
  if (expectedSize != null) expect(size, expectedSize);
  expect(
    colors.length,
    greaterThan(12),
    reason:
        'A resized texture must contain a detailed frame, not a stretched single pixel',
  );
  expect(
    colored,
    greaterThan(50),
    reason: 'The native texture must contain decoded video pixels',
  );
}
