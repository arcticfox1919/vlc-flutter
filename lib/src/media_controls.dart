part of 'player.dart';

enum VlcTrackType { audio, video, subtitle }

enum VlcNavigation { activate, up, down, left, right, popup }

enum VlcMetadata {
  title,
  artist,
  genre,
  copyright,
  album,
  trackNumber,
  description,
  rating,
  date,
  setting,
  url,
  language,
  nowPlaying,
  publisher,
  encodedBy,
  artworkUrl,
  trackId,
  trackTotal,
  director,
  season,
  episode,
  showName,
  actors,
  albumArtist,
  discNumber,
}

@immutable
class VlcTrack {
  VlcTrack._(this.type, Map<String, dynamic> row)
    : id = row['id'] as String,
      name = row['name'] as String? ?? '',
      language = row['language'] as String? ?? '',
      selected = row['selected'] as bool,
      bitrate = row['bitrate'] as int? ?? 0,
      width = row['width'] as int?,
      height = row['height'] as int?,
      frameRateNumerator = row['fpsNum'] as int?,
      frameRateDenominator = row['fpsDen'] as int?,
      channels = row['channels'] as int?,
      sampleRate = row['sampleRate'] as int?;
  final VlcTrackType type;
  final String id, name, language;
  final bool selected;
  final int bitrate;
  final int? width,
      height,
      frameRateNumerator,
      frameRateDenominator,
      channels,
      sampleRate;
  double? get frameRate =>
      (frameRateDenominator ?? 0) > 0 && frameRateNumerator != null
      ? frameRateNumerator! / frameRateDenominator!
      : null;
}

@immutable
class VlcMediaStats {
  VlcMediaStats._(Map<String, dynamic> row)
    : readBytes = row['readBytes'] as int,
      inputBitrate = (row['inputBitrate'] as num).toDouble(),
      demuxReadBytes = row['demuxReadBytes'] as int,
      demuxBitrate = (row['demuxBitrate'] as num).toDouble(),
      demuxCorrupted = row['demuxCorrupted'] as int,
      demuxDiscontinuity = row['demuxDiscontinuity'] as int,
      decodedVideo = row['decodedVideo'] as int,
      decodedAudio = row['decodedAudio'] as int,
      displayedPictures = row['displayedPictures'] as int,
      lostPictures = row['lostPictures'] as int;
  final int readBytes, demuxReadBytes, demuxCorrupted, demuxDiscontinuity;
  final int decodedVideo, decodedAudio, displayedPictures, lostPictures;

  /// Raw LibVLC rates, in bytes per microsecond.
  final double inputBitrate, demuxBitrate;
}

void _validateText(String text) {
  if (text.contains('\x00')) {
    throw ArgumentError('Embedded NUL in VLC argument');
  }
}

void _validateSource(String uri, String path) {
  _validateText(uri);
  _validateText(path);
  if (uri.trim().isEmpty == path.trim().isEmpty ||
      (uri.isNotEmpty && path.isNotEmpty)) {
    throw ArgumentError('Supply exactly one non-empty URI or path');
  }
}

int _index(int value) => RangeError.checkValueInInterval(value, 0, 0x7fffffff);
int _timeMs(int ms) => RangeError.checkValueInInterval(ms, 0, 9223372036854775);
double _position(double position) {
  if (!position.isFinite || position < 0 || position > 1) {
    throw ArgumentError.value(position, 'position');
  }
  return position;
}

extension VlcMediaControls on VlcPlayerController {
  Future<List<VlcTrack>> getTracks(VlcTrackType type) async {
    final rows =
        jsonDecode(await _vlcApi.tracks(type.index, await _liveId())) as List;
    return List.unmodifiable(
      rows.map((row) => VlcTrack._(type, row as Map<String, dynamic>)),
    );
  }

  Future<List<VlcTrack>> getSelectedTracks(VlcTrackType type) async =>
      (await getTracks(type)).where((t) => t.selected).toList(growable: false);

  /// Encoded frame dimensions, independent of the Flutter texture size.
  Future<Size?> getVideoSize() async {
    final video = (await getSelectedTracks(VlcTrackType.video)).firstOrNull;
    if ((video?.width ?? 0) <= 0 || (video?.height ?? 0) <= 0) return null;
    return Size(video!.width!.toDouble(), video.height!.toDouble());
  }

  Future<bool> selectTrack(String id) async {
    _validateText(id);
    if (id.isEmpty) throw ArgumentError.value(id);
    return _vlcApi.selectTrack(id, await _liveId());
  }

  Future<void> selectTracks(VlcTrackType type, List<String> ids) async {
    if (ids.isEmpty || (type == VlcTrackType.audio && ids.length > 1)) {
      throw ArgumentError.value(ids);
    }
    for (final id in ids) {
      _validateText(id);
      if (id.isEmpty || id.contains(',')) throw ArgumentError.value(id);
    }
    return _vlcApi.selectTracks(type.index, ids.join(','), await _liveId());
  }

  Future<void> unselectTracks(VlcTrackType type) async =>
      _vlcApi.unselectTracks(type.index, await _liveId());
  Future<Duration> getAudioDelay() async =>
      Duration(microseconds: await _vlcApi.getAudioDelay(await _liveId()));
  Future<bool> setAudioDelay(Duration value) async =>
      _vlcApi.setAudioDelay(value.inMicroseconds, await _liveId());
  Future<Duration> getSubtitleDelay() async =>
      Duration(microseconds: await _vlcApi.getSubtitleDelay(await _liveId()));
  Future<bool> setSubtitleDelay(Duration value) async =>
      _vlcApi.setSubtitleDelay(value.inMicroseconds, await _liveId());

  /// Both platforms implement mute by saving and restoring playback volume.
  Future<bool> isMuted() async => await getVolume() == 0;
  Future<void> setMuted(bool muted) async {
    final volume = await getVolume();
    if (volume < 0) throw StateError('Volume unavailable');
    if ((volume == 0) == muted) return;
    if (muted) _unmutedVolume = volume;
    if (await setVolume(muted ? 0 : _unmutedVolume) < 0) {
      throw StateError('Volume change failed');
    }
  }

  Future<int> getChapter() async => _vlcApi.getChapter(await _liveId());
  Future<void> setChapter(int value) async =>
      _vlcApi.setChapter(_index(value), await _liveId());
  Future<void> nextChapter() async => _vlcApi.nextChapter(await _liveId());
  Future<void> previousChapter() async =>
      _vlcApi.previousChapter(await _liveId());
  Future<int> getTitle() async => _vlcApi.getTitle(await _liveId());
  Future<void> setTitle(int value) async =>
      _vlcApi.setTitle(_index(value), await _liveId());
  Future<void> navigate(VlcNavigation action) async =>
      _vlcApi.navigate(action.index, await _liveId());

  Future<int> getTeletext() async => _vlcApi.getTeletext(await _liveId());
  Future<void> setTeletext(int page) async => _vlcApi.setTeletext(
    RangeError.checkValueInInterval(page, 0, 999),
    await _liveId(),
  );
  Future<bool> getTeletextTransparency() async =>
      _vlcApi.getTeletextTransparency(await _liveId());
  Future<void> setTeletextTransparency(bool enabled) async =>
      _vlcApi.setTeletextTransparency(enabled, await _liveId());
  Future<String?> getMetadata(VlcMetadata field) async {
    final value = await _vlcApi.metadata(field.index, await _liveId());
    return value.isEmpty ? null : value;
  }

  Future<VlcMediaStats?> getStatistics() async {
    final value = await _vlcApi.statistics(await _liveId());
    return value.isEmpty
        ? null
        : VlcMediaStats._(jsonDecode(value) as Map<String, dynamic>);
  }

  Future<List<String>> getEqualizerPresets() async => List<String>.unmodifiable(
    jsonDecode(await _vlcApi.equalizerPresets(await _liveId())) as List,
  );

  /// Pass null to disable equalization.
  Future<bool> setEqualizerPreset(int? index) async => _vlcApi
      .setEqualizerPreset(index == null ? -1 : _index(index), await _liveId());

  /// Capture the current output as PNG, without Flutter overlays.
  Future<Uint8List> takeSnapshot() async {
    final id = await _liveId();
    final dir = await Directory.systemTemp.createTemp('vlc_frame_');
    try {
      final file = File('${dir.path}/frame.png');
      await _vlcApi.snapshot(file.path, id);
      return await file.readAsBytes();
    } finally {
      await dir.delete(recursive: true);
    }
  }

  Future<void> seekFast(Duration time) async =>
      _vlcApi.seekFast(_timeMs(time.inMilliseconds), await _liveId());
  Future<void> seekPositionFast(double position) async =>
      _vlcApi.seekPositionFast(_position(position), await _liveId());

  /// Use trusted per-media LibVLC options only, e.g. ':network-caching=1000'.
  Future<void> openMedia({
    String uri = '',
    String path = '',
    List<String> options = const [],
    bool autoplay = true,
  }) async {
    _validateSource(uri, path);
    for (final option in options) {
      _validateText(option);
      if (!option.startsWith(':') || option.length < 2) {
        throw ArgumentError.value(option);
      }
    }
    final mediaOptions = List<String>.of(options);
    await _openSource(uri, path, (location, file, id) {
      final spec = jsonEncode({
        'uri': location,
        'path': file,
        'options': mediaOptions,
      });
      return _vlcApi.openMedia(spec, autoplay, id);
    });
  }
}
