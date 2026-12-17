import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vlc_flutter/vlc_flutter.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('HTTP playback keeps reporting time after the first buffer', (
    tester,
  ) async {
    final data = await rootBundle.load('integration_test/fixtures/sample.mp4');
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    const referrer = 'https://example.com/player';
    final referrers = <String?>[];
    server.listen((request) async {
      referrers.add(request.headers.value(HttpHeaders.refererHeader));
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final start = int.parse(range?.split('=').last.split('-').first ?? '0');
      final response = request.response;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
      if (range != null) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${bytes.length - 1}/${bytes.length}',
        );
      }
      response.contentLength = bytes.length - start;
      try {
        response.add(bytes.sublist(start));
        await response.close();
      } on SocketException {
        // A new range request can supersede a response in flight.
      }
    });
    final player = VlcPlayerController(
      args: const ['--http-referrer=$referrer'],
    );
    addTearDown(player.close);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 320,
            height: 180,
            child: VlcPlayerView(controller: player),
          ),
        ),
      ),
    );
    final progress = player.onEvent.firstWhere(
      (e) => (e.timeChanged ?? 0) >= 1800,
    );
    await player.setDataSource(
      uri: 'http://127.0.0.1:${server.port}/sample.mp4',
    );
    await player.play();
    await progress.timeout(const Duration(seconds: 15));
    expect(referrers, contains(referrer));
    expect(player.value.state, VlcPlayerState.playing);
    expect(await player.getTime(), greaterThan(1500));
    final paused = player.onPlayerState.firstWhere(
      (s) => s == VlcPlayerState.paused,
    );
    await player.pause();
    await paused.timeout(const Duration(seconds: 5));
    final times = <int>[];
    final subscription = player.onEvent.listen((e) {
      if (e.timeChanged != null) times.add(e.timeChanged!);
    });
    await tester.pump(const Duration(seconds: 1));
    await subscription.cancel();
    expect(times.toSet().length, lessThanOrEqualTo(1));
  });
}
