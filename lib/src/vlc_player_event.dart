part of 'player.dart';

@immutable
class VlcPlayerEvent {
  VlcPlayerEvent._fromNative(PlayerEvent e)
    : type = VlcNativeEventType.getType(e.type),
      buffering = e.buffering,
      timeChanged = e.time,
      lengthChanged = e.length,
      positionChanged = e.position,
      voutCount = e.voutCount,
      esChangedType = e.esType,
      esChangedID = e.esId,
      seekable = e.seekable,
      pausable = e.pausable,
      recording = e.recording,
      recordPath = e.recordPath,
      error = e.error,
      videoWidth = e.videoWidth,
      videoHeight = e.videoHeight,
      esChangedTrackId = e.trackId;
  final VlcEventType type;
  final double? buffering;
  final int? timeChanged;
  final int? lengthChanged;
  final double? positionChanged;
  final int? voutCount;
  final int? esChangedType;
  final int? esChangedID;
  final int? videoWidth, videoHeight;
  final String? esChangedTrackId;
  final bool? seekable;
  final bool? pausable;
  final bool? recording;
  final String? recordPath;
  final String? error;

  @override
  String toString() =>
      'VlcPlayerEvent(type: $type, time: $timeChanged, position: $positionChanged, error: $error)';
}

class VlcNativeEventType {
  static const int mediaChanged = 0x100;
  static const int opening = 0x102;
  static const int buffering = 0x103;
  static const int playing = 0x104;
  static const int paused = 0x105;
  static const int stopped = 0x106;
  static const int endReached = 0x109;
  static const int encounteredError = 0x10a;
  static const int timeChanged = 0x10b;
  static const int positionChanged = 0x10c;
  static const int seekableChanged = 0x10d;
  static const int pausableChanged = 0x10e;
  static const int lengthChanged = 0x111;
  static const int vout = 0x112;
  static const int esAdded = 0x114;
  static const int esDeleted = 0x115;
  static const int esSelected = 0x116;
  static const int recordingError = 0x201;
  static const int videoSizeChanged = 0x200;
  static const int recordChanged = 0x11e;

  static const Map<int, VlcEventType> _map = {
    mediaChanged: VlcEventType.mediaChanged,
    opening: VlcEventType.opening,
    buffering: VlcEventType.buffering,
    playing: VlcEventType.playing,
    paused: VlcEventType.paused,
    stopped: VlcEventType.stopped,
    endReached: VlcEventType.endReached,
    encounteredError: VlcEventType.encounteredError,
    timeChanged: VlcEventType.timeChanged,
    positionChanged: VlcEventType.positionChanged,
    seekableChanged: VlcEventType.seekableChanged,
    pausableChanged: VlcEventType.pausableChanged,
    lengthChanged: VlcEventType.lengthChanged,
    vout: VlcEventType.vout,
    esAdded: VlcEventType.esAdded,
    esDeleted: VlcEventType.esDeleted,
    esSelected: VlcEventType.esSelected,
    recordingError: VlcEventType.recordingError,
    videoSizeChanged: VlcEventType.videoSizeChanged,
    recordChanged: VlcEventType.recordChanged,
  };

  static VlcEventType getType(int type) {
    return _map[type] ?? VlcEventType.unknown;
  }
}
