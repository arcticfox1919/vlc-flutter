import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:vlc_flutter/core/vlc_player_api.g.dart';
import 'package:vlc_flutter/vlc_flutter.dart';
import 'package:vlc_flutter_example/main.dart';

class _Api extends VLCPlayerApi {
  @override
  Future<int> create(List<String> options) async => 1;
  @override
  Future<void> dispose(int vid) async {}
  @override
  Future<void> setDefaultBufferSize(
    int width,
    int height,
    int textureId,
  ) async {}
  @override
  Future<void> play(String uri, String path, int textureId) async {
    plays++;
  }

  int plays = 0;
}

void main() {
  testWidgets('example controls call the supplied controller', (tester) async {
    final api = _Api();
    final controller = VlcPlayerController(api: api);
    await tester.pumpWidget(MyApp(controller: controller));
    await tester.pump();
    expect(find.text('VLC player'), findsOneWidget);
    await tester.tap(find.text('Play'));
    await tester.pump();
    expect(api.plays, 1);
    await tester.pumpWidget(const SizedBox());
    await controller.close();
  });
}
