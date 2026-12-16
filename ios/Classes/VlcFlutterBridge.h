#ifndef VLC_FLUTTER_BRIDGE_H
#define VLC_FLUTTER_BRIDGE_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Stable control ABI, also reusable by future desktop texture adapters.
// Payloads contain control data only. Video buffers never cross this ABI.
enum VlcOperation {
  VLC_CREATE = 1, VLC_DISPOSE, VLC_RELEASE, VLC_SIZE, VLC_SOURCE,
  VLC_SET_VIDEO_SCALE, VLC_GET_VIDEO_SCALE, VLC_PLAY, VLC_STOP,
  VLC_GET_SCALE, VLC_SET_SCALE, VLC_GET_ASPECT, VLC_SET_ASPECT,
  VLC_SET_RATE, VLC_GET_RATE, VLC_IS_PLAYING, VLC_IS_SEEKABLE,
  VLC_PAUSE, VLC_STATE, VLC_GET_VOLUME, VLC_SET_VOLUME,
  VLC_GET_TIME, VLC_SET_TIME, VLC_GET_POSITION, VLC_SET_POSITION,
  VLC_LENGTH, VLC_SLAVE, VLC_TITLE,
  VLC_TRACKS,
  VLC_SELECT_TRACK,
  VLC_SELECT_TRACKS,
  VLC_UNSELECT_TRACKS,
  VLC_GET_AUDIO_DELAY,
  VLC_SET_AUDIO_DELAY,
  VLC_GET_SUBTITLE_DELAY,
  VLC_SET_SUBTITLE_DELAY,
  VLC_GET_CHAPTER,
  VLC_SET_CHAPTER,
  VLC_NEXT_CHAPTER,
  VLC_PREVIOUS_CHAPTER,
  VLC_GET_TITLE,
  VLC_SET_TITLE,
  VLC_NAVIGATE,
  VLC_GET_TELETEXT,
  VLC_SET_TELETEXT,
  VLC_GET_TELETEXT_TRANSPARENCY,
  VLC_SET_TELETEXT_TRANSPARENCY,
  VLC_METADATA,
  VLC_STATISTICS,
  VLC_EQUALIZER_PRESETS,
  VLC_SET_EQUALIZER_PRESET,
  VLC_OPEN_MEDIA,
  VLC_SNAPSHOT,
  VLC_SEEK_FAST,
  VLC_SEEK_POSITION_FAST,
  VLC_SET_RECORDING
};

typedef struct VlcRequest {
  int64_t request;
  int64_t player;
  int32_t operation;
  int64_t integer;
  int64_t integer2;
  double real;
  const char *text;
  const char *text2;
} VlcRequest;

typedef struct VlcMessage {
  int64_t request; // Zero for an unsolicited player event.
  int64_t player;
  int32_t status; // Zero on success, nonzero with an error in text.
  int32_t type;   // LibVLC event type for events, zero for replies.
  int64_t integer;
  int64_t integer2;
  double real;
  const char *text;
} VlcMessage;

typedef void (*VlcReply)(VlcMessage *message);

// Input strings are copied before returning. A reply transfers message ownership
// to Dart, which must call vlc_flutter_message_free even for a late reply.
__attribute__((visibility("default"), used))
void vlc_flutter_submit(int64_t engine, const VlcRequest *request, VlcReply reply);
__attribute__((visibility("default"), used))
void vlc_flutter_message_free(VlcMessage *message);
#ifdef __cplusplus
}
#endif
#endif
