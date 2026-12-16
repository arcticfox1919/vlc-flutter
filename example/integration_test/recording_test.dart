import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vlc_flutter/vlc_flutter.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('record a stream across a resize and replay the result', (
    tester,
  ) async {
    const live = String.fromEnvironment('VLC_TEST_STREAM');
    final folder = await Directory.systemTemp.createTemp('vlc_capture_');
    final input = File('${folder.path}/input.mp4');
    if (live.isEmpty) {
      final data = await rootBundle.load(
        'integration_test/fixtures/sample.mp4',
      );
      await input.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }
    final output = await Directory('${folder.path}/recordings').create();
    final controller = VlcPlayerController();
    addTearDown(() async {
      await controller.close();
      await folder.delete(recursive: true);
    });
    Future<void> show(VlcPlayerController player, double width) async {
      await tester.pumpWidget(
        Center(
          child: SizedBox(
            width: width,
            height: width * 9 / 16,
            child: VlcPlayerView(controller: player),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> waitForFrame(VlcPlayerController player) async {
      final timer = Stopwatch()..start();
      while (timer.elapsed < const Duration(seconds: 25)) {
        if (player.value.state == VlcPlayerState.error) {
          fail(player.value.error ?? 'Playback failed');
        }
        final stats = await player.getStatistics();
        if (stats != null && stats.displayedPictures > 2) return;
        await tester.pump(const Duration(milliseconds: 100));
      }
      fail('No displayed video frames');
    }

    await show(controller, 320);
    await controller.openMedia(uri: live, path: live.isEmpty ? input.path : '');
    await waitForFrame(controller);
    expect(await controller.getVideoSize(), isNotNull);
    expect((await controller.takeSnapshot()).take(4), [137, 80, 78, 71]);
    await controller.startRecording(output.path);
    await show(controller, 240);
    await tester.pump(const Duration(seconds: 4));
    expect(controller.isRecording, isTrue);
    final path = await controller.stopRecording();
    expect(await File(path).length(), greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    await controller.close();

    // Use a fresh decoder so cached frames cannot satisfy the replay check.
    final replay = VlcPlayerController();
    try {
      await show(replay, 320);
      await replay.play(path: path);
      await waitForFrame(replay);
    } finally {
      await replay.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
