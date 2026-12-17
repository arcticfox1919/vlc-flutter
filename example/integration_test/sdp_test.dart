import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vlc_flutter/vlc_flutter.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('bundled SDP plays H.264 RTP from loopback', (tester) async {
    final controller = VlcPlayerController();
    addTearDown(controller.close);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 180,
            height: 180,
            child: VlcPlayerView(controller: controller),
          ),
        ),
      ),
    );
    final socket = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(socket.close);
    // Single-NAL RTP packets: SPS, PPS and a 64x64 red IDR from libx264.
    final units = [
      'Z0LACtoQmwEQAAADABAAAAMBSPEiag==',
      'aM4PyA==',
      'ZYiEOhGKAAIY8cAAQPY4AAh5ScnJ1111111111114A==',
    ].map(base64Decode).toList();
    var sequence = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      for (final unit in units) {
        final header = ByteData(12)
          ..setUint8(0, 0x80)
          ..setUint8(1, unit == units.last ? 0xe0 : 0x60)
          ..setUint16(2, sequence++)
          ..setUint32(4, timer.tick * 9000)
          ..setUint32(8, 12345);
        socket.send(
          [...header.buffer.asUint8List(), ...unit],
          InternetAddress.loopbackIPv4,
          25002,
        );
      }
    });
    addTearDown(timer.cancel);
    await controller.setDataSource(path: 'assets/rtp.sdp');
    final video = controller.onEvent.firstWhere(
      (e) => (e.voutCount ?? 0) > 0 || e.error != null,
    );
    await controller.play();
    final event = await video.timeout(const Duration(seconds: 15));
    expect(event.error, isNull);
    expect(event.voutCount, greaterThan(0));
  });
}
