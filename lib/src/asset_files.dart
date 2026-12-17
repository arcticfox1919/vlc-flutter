part of 'player.dart';

/// LibVLC opens files asynchronously and may reopen them after a surface resize.
class _AssetFiles {
  final _files = <(AssetBundle, String), Future<File>>{};
  final _writes = <Future<File>>[];
  bool _closed = false;

  Future<String> resolve(String key, AssetBundle bundle) async {
    if (_closed) throw StateError('Player closed');
    final id = (bundle, key);
    final pending = _files.putIfAbsent(id, () async {
      final data = await bundle.load(key);
      if (_closed) throw StateError('Player closed');
      // Preserve the extension for demuxer selection without trusting the path.
      final suffix = RegExp(r'\.[a-zA-Z0-9]{1,16}$').firstMatch(key)?[0] ?? '';
      final write = _write(
        suffix,
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      _writes.add(write);
      return write;
    });
    try {
      return (await pending).path;
    } catch (_) {
      if (identical(_files[id], pending)) _files.remove(id);
      rethrow;
    }
  }

  Future<File> _write(String suffix, List<int> bytes) async {
    final dir = await Directory.systemTemp.createTemp('vlc_asset_');
    try {
      return await File('${dir.path}/media$suffix').writeAsBytes(bytes);
    } catch (_) {
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> close() async {
    _closed = true;
    _files.clear();
    // Await disk writes, never a custom bundle that might not complete.
    await Future.wait(
      _writes.map((pending) async {
        File file;
        try {
          file = await pending;
        } catch (_) {
          return; // Failed writes already removed their directory.
        }
        if (await file.parent.exists()) {
          await file.parent.delete(recursive: true);
        }
      }),
    );
    _writes.clear();
  }
}
