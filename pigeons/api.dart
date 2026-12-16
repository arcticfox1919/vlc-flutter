import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    appDirectory: 'example/',
    dartOut: 'lib/core/vlc_player_api.g.dart',
    kotlinOut: 'android/src/main/kotlin/xyz/bczl/vlc_flutter/VLCPlayerApi.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'xyz.bczl.vlc_flutter',
      useJni: true,
      jniClassPaths: [
        'example/build/vlc_flutter/intermediates/built_in_kotlinc/release/compileReleaseKotlin/classes',
      ],
    ),
  ),
)
class PlayerEvent {
  PlayerEvent({
    required this.type,
    this.buffering,
    this.time,
    this.length,
    this.position,
    this.voutCount,
    this.esType,
    this.esId,
    this.seekable,
    this.pausable,
    this.recording,
    this.recordPath,
    this.error,
    this.videoWidth,
    this.videoHeight,
    this.trackId,
  });
  int type;
  double? buffering;
  int? time;
  int? length;
  double? position;
  int? voutCount;
  int? esType;
  int? esId;
  bool? seekable;
  bool? pausable;
  bool? recording;
  String? recordPath;
  String? error;
  int? videoWidth;
  int? videoHeight;
  String? trackId;
}

@FlutterApi()
abstract class VlcPlayerEventsApi {
  @async
  void onEvent(int textureId, PlayerEvent event);
}

@HostApi()
abstract class VLCPlayerApi {
  @async
  int create(List<String> options);

  @async
  void dispose(int vid);

  @async
  void release();

  @async
  void setDefaultBufferSize(int width, int height, int textureId);

  @async
  void setDataSource(String uri, String path, int textureId);

  @async
  void setVideoScale(int value, int textureId);

  @async
  int getVideoScale(int textureId);

  @async
  void play(String uri, String path, int textureId);

  @async
  void stop(int textureId);

  @async
  double getScale(int textureId);

  @async
  void setScale(double scale, int textureId);

  @async
  String getAspectRatio(int textureId);

  @async
  void setAspectRatio(String aspect, int textureId);

  @async
  void setRate(double rate, int textureId);

  @async
  double getRate(int textureId);

  @async
  bool isPlaying(int textureId);

  @async
  bool isSeekable(int textureId);

  @async
  void pause(int textureId);

  @async
  int getPlayerState(int textureId);

  @async
  int getVolume(int textureId);

  @async
  int setVolume(int volume, int textureId);

  @async
  int getTime(int textureId);

  @async
  int setTime(int time, int textureId);

  @async
  double getPosition(int textureId);

  @async
  void setPosition(double pos, int textureId);

  @async
  int getLength(int textureId);

  @async
  bool addSlave(int type, String uri, String path, bool select, int textureId);

  @async
  void setVideoTitleDisplay(int position, int timeout, int textureId);

  @async
  String tracks(int kind, int textureId);

  @async
  bool selectTrack(String trackId, int textureId);

  @async
  void selectTracks(int kind, String ids, int textureId);

  @async
  void unselectTracks(int kind, int textureId);

  @async
  int getAudioDelay(int textureId);

  @async
  bool setAudioDelay(int delay, int textureId);

  @async
  int getSubtitleDelay(int textureId);

  @async
  bool setSubtitleDelay(int delay, int textureId);

  @async
  int getChapter(int textureId);

  @async
  void setChapter(int chapter, int textureId);

  @async
  void nextChapter(int textureId);

  @async
  void previousChapter(int textureId);

  @async
  int getTitle(int textureId);

  @async
  void setTitle(int title, int textureId);

  @async
  void navigate(int action, int textureId);

  @async
  int getTeletext(int textureId);

  @async
  void setTeletext(int page, int textureId);

  @async
  bool getTeletextTransparency(int textureId);

  @async
  void setTeletextTransparency(bool enabled, int textureId);

  @async
  String metadata(int field, int textureId);

  @async
  String statistics(int textureId);

  @async
  String equalizerPresets(int textureId);

  @async
  bool setEqualizerPreset(int preset, int textureId);

  @async
  void openMedia(String sourceJson, bool autoplay, int textureId);

  @async
  void snapshot(String target, int textureId);

  @async
  void seekFast(int milliseconds, int textureId);

  @async
  void seekPositionFast(double position, int textureId);

  @async
  bool setRecording(bool enabled, String directory, int textureId);
}
