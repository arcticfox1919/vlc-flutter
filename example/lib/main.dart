import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vlc_flutter/vlc_flutter.dart';

void main() => runApp(const MyApp());

class MyApp extends StatefulWidget {
  const MyApp({super.key, this.controller});
  final VlcPlayerController? controller;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final VlcPlayerController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? VlcPlayerController();
    if (widget.controller == null) unawaited(_run(_load));
  }

  Future<void> _load() async {
    final data = await rootBundle.load('integration_test/fixtures/sample.mp4');
    final directory = await Directory.systemTemp.createTemp('vlc_example_');
    final file = await File('${directory.path}/sample.mp4').writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    await _controller.setDataSource(path: file.path);
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      if (_error != null) setState(() => _error = null);
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _record() async {
    final directory = await Directory.systemTemp.createTemp('vlc_recordings_');
    await _controller.startRecording(directory.path);
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('VLC player')),
      body: Column(
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: VlcPlayerView(controller: _controller),
          ),
          ValueListenableBuilder<VlcPlayerValue>(
            valueListenable: _controller,
            builder: (context, value, child) =>
                Text(_error ?? value.error ?? value.state.name),
          ),
          StreamBuilder<VlcRecordingState>(
            stream: _controller.onRecordingChanged,
            initialData: _controller.recordingState,
            builder: (context, state) => Text(
              state.data == VlcRecordingState.completed
                  ? 'Saved ${_controller.lastRecordingPath}'
                  : 'Recording ${state.data?.name}',
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => _run(_controller.play),
                child: const Text('Play'),
              ),
              TextButton(
                onPressed: () => _run(_controller.pause),
                child: const Text('Pause'),
              ),
              TextButton(
                onPressed: () => _run(_controller.stop),
                child: const Text('Stop'),
              ),
              TextButton(
                onPressed: () => _run(_record),
                child: const Text('Record'),
              ),
              TextButton(
                onPressed: () => _run(() async {
                  await _controller.stopRecording();
                }),
                child: const Text('Stop recording'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
