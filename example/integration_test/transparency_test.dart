import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vlc_flutter/vlc_flutter.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  for (final mode in [VlcTransparency.sideBySide, VlcTransparency.blackKey]) {
    final packed = mode == VlcTransparency.sideBySide;
    testWidgets('transparent video composites over blue with ${mode.name}', (
      tester,
    ) async {
      final controller = VlcPlayerController();
      addTearDown(controller.close);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: const Color(0xff0000ff),
            child: Center(
              child: SizedBox(
                width: 320,
                height: 180,
                child: VlcPlayerView(
                  controller: controller,
                  transparency: mode,
                ),
              ),
            ),
          ),
        ),
      );
      final progress = controller.onEvent.firstWhere(
        (event) => (event.timeChanged ?? 0) > 400,
      );
      await controller.playAsset(
        'integration_test/fixtures/alpha.${packed ? 'mp4' : 'webm'}',
      );
      await progress.timeout(const Duration(seconds: 15));
      if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
      await tester.pump(const Duration(milliseconds: 400));
      final png = await binding.takeScreenshot(
        'transparent-video-${mode.name}',
      );
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
      final image = (await codec.getNextFrame()).image;
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final ratio =
          image.width /
          (tester.view.physicalSize.width / tester.view.devicePixelRatio);
      List<int> pixel(int dx) {
        final n =
            ((image.height ~/ 2) * image.width +
                image.width ~/ 2 +
                (dx * ratio).round()) *
            4;
        return [for (var i = 0; i < 3; i++) data.getUint8(n + i)];
      }

      final transparent = pixel(-120);
      final black = pixel(-40);
      final red = pixel(40);
      image.dispose();
      codec.dispose();
      expect(
        transparent[2],
        greaterThan(200),
        reason: 'Background: $transparent, black: $black, red: $red',
      );
      if (packed) {
        expect(black, everyElement(lessThan(40)));
      } else {
        expect(black[2], greaterThan(200));
      }
      expect(
        red[0],
        greaterThan(200),
        reason: "Background $transparent, black $black, red $red",
      );
      expect(red[2], lessThan(40));
    }, skip: packed && !ui.ImageFilter.isShaderFilterSupported);
  }
}
