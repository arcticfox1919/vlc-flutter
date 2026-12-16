part of 'player.dart';

// The native state and scaling adapters use enum indices.
enum VlcPlayerState {
  idle,
  opening,
  buffering,
  playing,
  paused,
  stopped,
  ended,
  error,
}

enum VlcScaleType { bestFit, fitScreen, fill, ratio16x9, ratio4x3, original }

enum VlcEventType {
  mediaChanged,
  opening,
  buffering,
  playing,
  paused,
  stopped,
  endReached,
  encounteredError,
  timeChanged,
  positionChanged,
  seekableChanged,
  pausableChanged,
  lengthChanged,
  vout,
  esAdded,
  esDeleted,
  esSelected,
  recordChanged,
  unknown,
  videoSizeChanged,
  recordingError,
}

class VlcTitlePosition {
  static const disable = -1;
  static const center = 0;
  static const left = 1;
  static const right = 2;
  static const top = 3;
  static const topLeft = 4;
  static const topRight = 5;
  static const bottom = 6;
  static const bottomLeft = 7;
  static const bottomRight = 8;
}

enum VlcRecordingState {
  idle,
  starting,
  recording,
  stopping,
  completed,
  failed,
}
