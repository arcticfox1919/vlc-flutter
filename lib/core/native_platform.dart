import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

import 'vlc_bridge.g.dart';
import 'vlc_player_api.g.dart';

final _events = _PlayerEvents();

void attachPlayerEvents(int id, void Function(PlayerEvent) listener) {
  _events.listeners[id] = listener;
}

void detachPlayerEvents(int id) => _events.listeners.remove(id);

void dispatchPlayerEvent(int id, PlayerEvent event) =>
    _events.listeners[id]?.call(event);

VLCPlayerApi createPlayerApi() {
  if (PlatformDispatcher.instance.engineId == null) {
    throw StateError(
      "Create VlcPlayerController on its Flutter engine's root isolate.",
    );
  }
  if (Platform.isAndroid) {
    _events.register();
    return VLCPlayerApi.createWithNativeInteropApi();
  }
  if (Platform.isIOS) {
    return VLCPlayerApi(nativeInteropApi: _ApplePlayerApi.instance);
  }
  throw UnsupportedError(
    'VLC playback is currently supported on Android and iOS.',
  );
}

class _PlayerEvents implements VlcPlayerEventsApi {
  final listeners = <int, void Function(PlayerEvent)>{};
  bool _registered = false;

  void register() {
    if (_registered) return;
    VlcPlayerEventsApiRegistrar().register(this);
    _registered = true;
  }

  @override
  Future<void> onEvent(int textureId, PlayerEvent event) async {
    dispatchPlayerEvent(textureId, event);
  }
}

class _Reply {
  const _Reply(this.integer, this.real, this.text);
  final int integer;
  final double real;
  final String text;
}

/// Uses the generated C ABI directly. LibVLC and texture work stays native.
class _ApplePlayerApi implements VLCPlayerApiForNativeInterop {
  _ApplePlayerApi() {
    _callback = NativeCallable<Void Function(Pointer<VlcMessage>)>.listener(
      _receive,
    )..keepIsolateAlive = false;
  }

  static final instance = _ApplePlayerApi();
  final _bindings = VlcNativeBindings(DynamicLibrary.process());
  late final NativeCallable<Void Function(Pointer<VlcMessage>)> _callback;
  final _pending = <int, Completer<_Reply>>{};
  int _nextRequest = 0;

  void _receive(Pointer<VlcMessage> pointer) {
    try {
      final message = pointer.ref;
      final text = message.text == nullptr
          ? ''
          : message.text.cast<Utf8>().toDartString();
      if (message.request != 0) {
        final completer = _pending.remove(message.request);
        if (completer == null) {
          // A timed-out create can still register a texture on the native side.
          if (message.request < 0 && message.status == 0) {
            unawaited(dispose(message.integer).catchError((Object _) {}));
          }
          return;
        }
        if (message.status != 0) {
          completer.completeError(
            PlatformException(code: 'libvlc', message: text),
          );
        } else {
          completer.complete(_Reply(message.integer, message.real, text));
        }
        return;
      }
      final event = switch (message.type) {
        0x103 => PlayerEvent(type: message.type, buffering: message.real),
        0x10b => PlayerEvent(type: message.type, time: message.integer),
        0x10c => PlayerEvent(type: message.type, position: message.real),
        0x111 => PlayerEvent(type: message.type, length: message.integer),
        0x112 => PlayerEvent(type: message.type, voutCount: message.integer),
        0x10d => PlayerEvent(
          type: message.type,
          seekable: message.integer != 0,
        ),
        0x10e => PlayerEvent(
          type: message.type,
          pausable: message.integer != 0,
        ),
        0x11e => PlayerEvent(
          type: message.type,
          recording: message.integer != 0,
          recordPath: text,
        ),
        0x10a || 0x201 => PlayerEvent(type: message.type, error: text),
        0x200 => PlayerEvent(
          type: message.type,
          videoWidth: message.integer,
          videoHeight: message.integer2,
        ),
        0x114 || 0x115 || 0x116 => PlayerEvent(
          type: message.type,
          esType: message.integer,
          esId: int.tryParse(text),
          trackId: text,
        ),
        _ => PlayerEvent(type: message.type),
      };
      dispatchPlayerEvent(message.player, event);
    } finally {
      _bindings.vlc_flutter_message_free(pointer);
    }
  }

  Future<_Reply> _call(
    VlcOperation op, {
    int id = 0,
    int integer = 0,
    int integer2 = 0,
    double real = 0,
    String text = '',
    String text2 = '',
  }) {
    final engineId = PlatformDispatcher.instance.engineId;
    if (engineId == null) {
      throw StateError('A Flutter root isolate with an engine ID is required.');
    }
    final request = calloc<VlcRequest>();
    final a = text.toNativeUtf8();
    final b = text2.toNativeUtf8();
    final completer = Completer<_Reply>();
    final sequence = ++_nextRequest;
    final token = op == VlcOperation.VLC_CREATE ? -sequence : sequence;
    _pending[token] = completer;
    try {
      request.ref
        ..request = token
        ..player = id
        ..operation = op.value
        ..integer = integer
        ..integer2 = integer2
        ..real = real
        ..text = a.cast()
        ..text2 = b.cast();
      _bindings.vlc_flutter_submit(engineId, request, _callback.nativeFunction);
    } catch (error, stack) {
      _pending.remove(token);
      completer.completeError(error, stack);
    } finally {
      calloc.free(a);
      calloc.free(b);
      calloc.free(request);
    }
    return completer.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        _pending.remove(token);
        throw TimeoutException('LibVLC request timed out: ${op.name}');
      },
    );
  }

  @override
  Future<int> create(List<String> options) async =>
      (await _call(VlcOperation.VLC_CREATE, text: jsonEncode(options))).integer;
  @override
  Future<void> dispose(int vid) async {
    await _call(VlcOperation.VLC_DISPOSE, id: vid);
  }

  @override
  Future<void> release() async {
    await _call(VlcOperation.VLC_RELEASE);
  }

  @override
  Future<void> setDefaultBufferSize(
    int width,
    int height,
    int textureId,
  ) async {
    await _call(
      VlcOperation.VLC_SIZE,
      id: textureId,
      integer: width,
      integer2: height,
    );
  }

  @override
  Future<void> setDataSource(String uri, String path, int textureId) async {
    await _call(VlcOperation.VLC_SOURCE, id: textureId, text: uri, text2: path);
  }

  @override
  Future<void> setVideoScale(int value, int textureId) async {
    await _call(
      VlcOperation.VLC_SET_VIDEO_SCALE,
      id: textureId,
      integer: value,
    );
  }

  @override
  Future<int> getVideoScale(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_VIDEO_SCALE, id: textureId)).integer;
  @override
  Future<void> play(String uri, String path, int textureId) async {
    await _call(VlcOperation.VLC_PLAY, id: textureId, text: uri, text2: path);
  }

  @override
  Future<void> stop(int textureId) async {
    await _call(VlcOperation.VLC_STOP, id: textureId);
  }

  @override
  Future<double> getScale(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_SCALE, id: textureId)).real;
  @override
  Future<void> setScale(double scale, int textureId) async {
    await _call(VlcOperation.VLC_SET_SCALE, id: textureId, real: scale);
  }

  @override
  Future<String> getAspectRatio(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_ASPECT, id: textureId)).text;
  @override
  Future<void> setAspectRatio(String aspect, int textureId) async {
    await _call(VlcOperation.VLC_SET_ASPECT, id: textureId, text: aspect);
  }

  @override
  Future<void> setRate(double rate, int textureId) async {
    await _call(VlcOperation.VLC_SET_RATE, id: textureId, real: rate);
  }

  @override
  Future<double> getRate(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_RATE, id: textureId)).real;
  @override
  Future<bool> isPlaying(int textureId) async =>
      (await _call(VlcOperation.VLC_IS_PLAYING, id: textureId)).integer != 0;
  @override
  Future<bool> isSeekable(int textureId) async =>
      (await _call(VlcOperation.VLC_IS_SEEKABLE, id: textureId)).integer != 0;
  @override
  Future<void> pause(int textureId) async {
    await _call(VlcOperation.VLC_PAUSE, id: textureId);
  }

  @override
  Future<int> getPlayerState(int textureId) async =>
      (await _call(VlcOperation.VLC_STATE, id: textureId)).integer;
  @override
  Future<int> getVolume(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_VOLUME, id: textureId)).integer;
  @override
  Future<int> setVolume(int volume, int textureId) async => (await _call(
    VlcOperation.VLC_SET_VOLUME,
    id: textureId,
    integer: volume,
  )).integer;
  @override
  Future<int> getTime(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_TIME, id: textureId)).integer;
  @override
  Future<int> setTime(int time, int textureId) async => (await _call(
    VlcOperation.VLC_SET_TIME,
    id: textureId,
    integer: time,
  )).integer;
  @override
  Future<double> getPosition(int textureId) async =>
      (await _call(VlcOperation.VLC_GET_POSITION, id: textureId)).real;
  @override
  Future<void> setPosition(double pos, int textureId) async {
    await _call(VlcOperation.VLC_SET_POSITION, id: textureId, real: pos);
  }

  @override
  Future<int> getLength(int textureId) async =>
      (await _call(VlcOperation.VLC_LENGTH, id: textureId)).integer;
  @override
  Future<bool> addSlave(
    int type,
    String uri,
    String path,
    bool select,
    int textureId,
  ) async =>
      (await _call(
        VlcOperation.VLC_SLAVE,
        id: textureId,
        integer: type,
        integer2: select ? 1 : 0,
        text: uri,
        text2: path,
      )).integer !=
      0;
  @override
  Future<void> setVideoTitleDisplay(
    int position,
    int timeout,
    int textureId,
  ) async {
    await _call(
      VlcOperation.VLC_TITLE,
      id: textureId,
      integer: position,
      integer2: timeout,
    );
  }

  @override
  Future<String> tracks(int kind, int textureId) async {
    return (await _call(
      VlcOperation.VLC_TRACKS,
      id: textureId,
      integer: kind,
    )).text;
  }

  @override
  Future<bool> selectTrack(String trackId, int textureId) async {
    return (await _call(
          VlcOperation.VLC_SELECT_TRACK,
          id: textureId,
          text: trackId,
        )).integer !=
        0;
  }

  @override
  Future<void> selectTracks(int kind, String ids, int textureId) async {
    await _call(
      VlcOperation.VLC_SELECT_TRACKS,
      id: textureId,
      integer: kind,
      text: ids,
    );
  }

  @override
  Future<void> unselectTracks(int kind, int textureId) async {
    await _call(VlcOperation.VLC_UNSELECT_TRACKS, id: textureId, integer: kind);
  }

  @override
  Future<int> getAudioDelay(int textureId) async {
    return (await _call(
      VlcOperation.VLC_GET_AUDIO_DELAY,
      id: textureId,
    )).integer;
  }

  @override
  Future<bool> setAudioDelay(int delay, int textureId) async {
    return (await _call(
          VlcOperation.VLC_SET_AUDIO_DELAY,
          id: textureId,
          integer: delay,
        )).integer !=
        0;
  }

  @override
  Future<int> getSubtitleDelay(int textureId) async {
    return (await _call(
      VlcOperation.VLC_GET_SUBTITLE_DELAY,
      id: textureId,
    )).integer;
  }

  @override
  Future<bool> setSubtitleDelay(int delay, int textureId) async {
    return (await _call(
          VlcOperation.VLC_SET_SUBTITLE_DELAY,
          id: textureId,
          integer: delay,
        )).integer !=
        0;
  }

  @override
  Future<int> getChapter(int textureId) async {
    return (await _call(VlcOperation.VLC_GET_CHAPTER, id: textureId)).integer;
  }

  @override
  Future<void> setChapter(int chapter, int textureId) async {
    await _call(VlcOperation.VLC_SET_CHAPTER, id: textureId, integer: chapter);
  }

  @override
  Future<void> nextChapter(int textureId) async {
    await _call(VlcOperation.VLC_NEXT_CHAPTER, id: textureId);
  }

  @override
  Future<void> previousChapter(int textureId) async {
    await _call(VlcOperation.VLC_PREVIOUS_CHAPTER, id: textureId);
  }

  @override
  Future<int> getTitle(int textureId) async {
    return (await _call(VlcOperation.VLC_GET_TITLE, id: textureId)).integer;
  }

  @override
  Future<void> setTitle(int title, int textureId) async {
    await _call(VlcOperation.VLC_SET_TITLE, id: textureId, integer: title);
  }

  @override
  Future<void> navigate(int action, int textureId) async {
    await _call(VlcOperation.VLC_NAVIGATE, id: textureId, integer: action);
  }

  @override
  Future<int> getTeletext(int textureId) async {
    return (await _call(VlcOperation.VLC_GET_TELETEXT, id: textureId)).integer;
  }

  @override
  Future<void> setTeletext(int page, int textureId) async {
    await _call(VlcOperation.VLC_SET_TELETEXT, id: textureId, integer: page);
  }

  @override
  Future<bool> getTeletextTransparency(int textureId) async {
    return (await _call(
          VlcOperation.VLC_GET_TELETEXT_TRANSPARENCY,
          id: textureId,
        )).integer !=
        0;
  }

  @override
  Future<void> setTeletextTransparency(bool enabled, int textureId) async {
    await _call(
      VlcOperation.VLC_SET_TELETEXT_TRANSPARENCY,
      id: textureId,
      integer: enabled ? 1 : 0,
    );
  }

  @override
  Future<String> metadata(int field, int textureId) async {
    return (await _call(
      VlcOperation.VLC_METADATA,
      id: textureId,
      integer: field,
    )).text;
  }

  @override
  Future<String> statistics(int textureId) async {
    return (await _call(VlcOperation.VLC_STATISTICS, id: textureId)).text;
  }

  @override
  Future<String> equalizerPresets(int textureId) async {
    return (await _call(
      VlcOperation.VLC_EQUALIZER_PRESETS,
      id: textureId,
    )).text;
  }

  @override
  Future<bool> setEqualizerPreset(int preset, int textureId) async {
    return (await _call(
          VlcOperation.VLC_SET_EQUALIZER_PRESET,
          id: textureId,
          integer: preset,
        )).integer !=
        0;
  }

  @override
  Future<void> openMedia(
    String sourceJson,
    bool autoplay,
    int textureId,
  ) async {
    await _call(
      VlcOperation.VLC_OPEN_MEDIA,
      id: textureId,
      text: sourceJson,
      integer: autoplay ? 1 : 0,
    );
  }

  @override
  Future<void> snapshot(String target, int textureId) async {
    await _call(VlcOperation.VLC_SNAPSHOT, id: textureId, text: target);
  }

  @override
  Future<void> seekFast(int milliseconds, int textureId) async {
    await _call(
      VlcOperation.VLC_SEEK_FAST,
      id: textureId,
      integer: milliseconds,
    );
  }

  @override
  Future<void> seekPositionFast(double position, int textureId) async {
    await _call(
      VlcOperation.VLC_SEEK_POSITION_FAST,
      id: textureId,
      real: position,
    );
  }

  @override
  Future<bool> setRecording(
    bool enabled,
    String directory,
    int textureId,
  ) async {
    return (await _call(
          VlcOperation.VLC_SET_RECORDING,
          id: textureId,
          integer: enabled ? 1 : 0,
          text: directory,
        )).integer !=
        0;
  }
}
