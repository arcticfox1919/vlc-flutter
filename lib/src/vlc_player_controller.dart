part of 'player.dart';

const int _maxTexturePixels = 4096 * 4096;

class VlcPlayerController extends ChangeNotifier
    implements ValueListenable<VlcPlayerValue> {
  VlcPlayerController({
    List<String>? args,
    @visibleForTesting VLCPlayerApi? api,
  }) : _vlcApi = api ?? createPlayerApi() {
    args?.forEach(_validateText);
    _creation = _create(List<String>.unmodifiable(args ?? const []));
    // Keep creation errors observable without an unhandled Future if a widget
    // has not subscribed yet. The original future still reports the failure.
    unawaited(
      _creation.then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          if (!_isNeedDisposed) {
            value = VlcPlayerValue(
              state: VlcPlayerState.error,
              error: error.toString(),
            );
          }
        },
      ),
    );
  }

  final VLCPlayerApi _vlcApi;
  late final Future<int> _creation;
  Future<void>? _closing;
  int _textureId = -1;
  final _assets = _AssetFiles();
  _RtmpsRelay? _relay;
  int _sourceRevision = 0;
  int _unmutedVolume = 100;
  Future<int> _liveId() async {
    final id = await _creation;
    if (_isNeedDisposed) throw StateError('Player closed');
    return id;
  }

  void _checkSourceChange() {
    if (_recordingBusy) {
      throw StateError('Finish recording before stopping or switching media');
    }
  }

  bool _isNeedDisposed = false;
  VlcPlayerValue _value = const VlcPlayerValue.uninitialized();
  VlcPlayerState _playbackState = VlcPlayerState.idle;
  int _bufferWidth = 0;
  int _bufferHeight = 0;
  final _stateStreamController = StreamController<VlcPlayerState>.broadcast();
  late final _eventStreamController =
      StreamController<VlcPlayerEvent>.broadcast(
        onListen: _scheduleProgress,
        onCancel: _cancelProgress,
      );
  Timer? _progressTimer;

  void _cancelProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  // LibVLC can stop sending position callbacks after the initial HTTP
  // buffer. Native events take precedence, including during a clock read.
  void _scheduleProgress() {
    _cancelProgress();
    if (_isNeedDisposed ||
        _playbackState != VlcPlayerState.playing ||
        !_eventStreamController.hasListener) {
      return;
    }
    late final Timer timer;
    timer = Timer(const Duration(milliseconds: 350), () async {
      try {
        final time = await _vlcApi.getTime(_textureId);
        if (_progressTimer != timer || time < 0) return;
        _eventStreamController.add(
          VlcPlayerEvent._fromNative(
            PlayerEvent(type: VlcNativeEventType.timeChanged, time: time),
          ),
        );
        final position = await _vlcApi.getPosition(_textureId);
        if (_progressTimer == timer && position >= 0 && position <= 1) {
          _eventStreamController.add(
            VlcPlayerEvent._fromNative(
              PlayerEvent(
                type: VlcNativeEventType.positionChanged,
                position: position,
              ),
            ),
          );
        }
      } on Exception {
        // Native playback errors are reported by the player event stream.
      } finally {
        if (_progressTimer == timer) _scheduleProgress();
      }
    });
    _progressTimer = timer;
  }

  Future<int> _create(List<String> args) async {
    final id = await _vlcApi.create(args);
    _textureId = id;
    if (!_isNeedDisposed) attachPlayerEvents(id, _eventHandler);
    return id;
  }

  Stream<VlcPlayerState> get onPlayerState => _stateStreamController.stream;
  Stream<VlcPlayerEvent> get onEvent => _eventStreamController.stream;
  Future<int> get textureId => _creation;
  Future<int> _ensureInitialized() => _creation;

  void _eventHandler(PlayerEvent event) {
    if (_isNeedDisposed) return;
    if (event.type == VlcNativeEventType.recordingError) {
      if (_recordingBusy) {
        _recordFailure(StateError(event.error ?? 'Recording failed'));
      }
      _eventStreamController.add(VlcPlayerEvent._fromNative(event));
      return;
    }
    if (event.type == VlcNativeEventType.recordChanged) _recordEvent(event);
    if (event.type == VlcNativeEventType.encounteredError ||
        event.type == VlcNativeEventType.endReached ||
        event.type == VlcNativeEventType.stopped) {
      if (_recordingBusy && _recordingState != VlcRecordingState.stopping) {
        _recordFailure(
          StateError(event.error ?? 'Playback ended during recording'),
        );
      }
    }
    final state = switch (event.type) {
      VlcNativeEventType.opening => VlcPlayerState.opening,
      VlcNativeEventType.playing => VlcPlayerState.playing,
      VlcNativeEventType.paused => VlcPlayerState.paused,
      VlcNativeEventType.stopped => VlcPlayerState.stopped,
      VlcNativeEventType.endReached => VlcPlayerState.ended,
      VlcNativeEventType.encounteredError => VlcPlayerState.error,
      _ => null,
    };
    if (state != null) {
      _playbackState = state;
      _changeState(state);
    }
    if (state != null || event.type == VlcNativeEventType.timeChanged) {
      _scheduleProgress();
    }
    if (event.type == VlcNativeEventType.buffering) {
      if ((event.buffering ?? 100) < 100 &&
          (_playbackState == VlcPlayerState.opening ||
              _playbackState == VlcPlayerState.playing)) {
        _changeState(VlcPlayerState.buffering);
      } else if (_value.state == VlcPlayerState.buffering) {
        _changeState(_playbackState);
      }
    }
    if (event.error != null) {
      value = VlcPlayerValue(state: VlcPlayerState.error, error: event.error);
    }
    _eventStreamController.add(VlcPlayerEvent._fromNative(event));
  }

  /// Logical size with an explicit view's pixel ratio. Widgets pass physical pixels.
  Future<void> setBufferSize(
    int width,
    int height, {
    double devicePixelRatio = 1,
  }) => setPhysicalBufferSize(
    (width * devicePixelRatio).round(),
    (height * devicePixelRatio).round(),
  );

  Future<void> setPhysicalBufferSize(int width, int height) async {
    if (_isNeedDisposed || width <= 0 || height <= 0) return;
    if (width > 16384 || height > 16384 || width * height > _maxTexturePixels) {
      throw ArgumentError('Texture exceeds the pixel budget');
    }
    await _creation;
    if (_recordingBusy) {
      _deferredSize = (width, height);
      return;
    }
    if (_isNeedDisposed || (_bufferWidth == width && _bufferHeight == height)) {
      return;
    }
    _bufferWidth = width;
    _bufferHeight = height;
    try {
      await _vlcApi.setDefaultBufferSize(width, height, _textureId);
    } catch (_) {
      _bufferWidth = 0;
      _bufferHeight = 0;
      rethrow;
    }
  }

  /// Releases native resources, including a player whose creation is still pending.
  /// Call [close] when the caller needs to await native teardown.
  @override
  void dispose() {
    if (_isNeedDisposed) return;
    _isNeedDisposed = true;
    _cancelProgress();
    _deferredSize = null;
    if (_recordingBusy) _recordFailure(StateError('Player closed'));
    unawaited(_recordStates.close());
    detachPlayerEvents(_textureId);
    _closing = _close();
    unawaited(
      _closing!.catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'vlc_flutter',
          ),
        );
      }),
    );
    super.dispose();
  }

  Future<void> close() {
    dispose();
    return _closing!;
  }

  Future<void> _close() async {
    try {
      int id;
      try {
        id = await _creation;
      } catch (_) {
        return;
      }
      detachPlayerEvents(id);
      try {
        await _relay?.close();
      } finally {
        await _vlcApi.dispose(id);
      }
    } finally {
      unawaited(_stateStreamController.close());
      unawaited(_eventStreamController.close());
      await _assets.close();
    }
  }

  /// Opens a Flutter asset using a private file retained until [close].
  Future<void> playAsset(
    String key, {
    AssetBundle? bundle,
    bool autoplay = true,
  }) => _openSource(
    '',
    key,
    autoplay ? _vlcApi.play : _vlcApi.setDataSource,
    bundle: bundle ?? rootBundle,
  );

  Future<void> _openSource(
    String uri,
    String path,
    Future<void> Function(String, String, int) submit, {
    AssetBundle? bundle,
  }) async {
    _validateSource(uri, path);
    _checkSourceChange();
    final revision = ++_sourceRevision;
    final id = await _liveId();
    if (bundle != null ||
        (path.startsWith('assets/') && !await File(path).exists())) {
      path = await _assets.resolve(path, bundle ?? rootBundle);
    }
    _RtmpsRelay? next;
    if (uri.toLowerCase().startsWith('rtmps:')) {
      next = await _RtmpsRelay.bind(Uri.parse(uri));
      uri = next.location;
    }
    try {
      if (_isNeedDisposed || revision != _sourceRevision) return;
      _checkSourceChange();
      _cancelProgress();
      await submit(uri, path, id);
      if (_isNeedDisposed || revision != _sourceRevision) return;
      final previous = _relay;
      _relay = next;
      next = null;
      await previous?.close();
    } finally {
      await next?.close();
    }
  }

  /// Set a URI, local file or bundled assets/ path without starting playback.
  Future<void> setDataSource({String uri = '', String path = ''}) =>
      _openSource(uri, path, _vlcApi.setDataSource);

  ///
  /// Play the media
  ///
  /// [uri] Uri of the media to play
  /// [path] Path of the media file to play
  ///
  Future<void> play({String uri = '', String path = ''}) async {
    if (uri.isNotEmpty || path.isNotEmpty) {
      return _openSource(uri, path, _vlcApi.play);
    }
    await _ensureInitialized();
    if (!_isNeedDisposed) await _vlcApi.play('', '', _textureId);
  }

  ///
  /// Set the video scale type, by default, scaletype is set to VlcScaleType.bestFit
  ///  [VlcScaleType] to rule the video surface filling
  ///
  Future<void> setVideoScale(VlcScaleType type) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    await _vlcApi.setVideoScale(type.index, _textureId);
  }

  ///
  /// Get the current video scale type
  /// return the current [VlcScaleType] used by MediaPlayer
  ///
  Future<VlcScaleType> getVideoScale() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return VlcScaleType.bestFit;
    var index = await _vlcApi.getVideoScale(_textureId);
    return index >= 0 && index < VlcScaleType.values.length
        ? VlcScaleType.values[index]
        : VlcScaleType.bestFit;
  }

  ///
  /// Stops the playing media
  ///
  Future<void> stop() async {
    _sourceRevision++;
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    if (isRecording) await stopRecording();
    _checkSourceChange();
    if (_isNeedDisposed) return;
    await _vlcApi.stop(_textureId);
  }

  ///
  /// Get the current video scaling factor
  ///
  /// return the currently configured zoom factor, or 0. if the video is set to fit to the
  /// output window/drawable automatically.
  ///
  Future<double> getScale() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    return await _vlcApi.getScale(_textureId);
  }

  ///
  /// Set the video scaling factor
  ///
  /// That is the ratio of the number of pixels on screen to the number of pixels in the original
  /// decoded video in each dimension. Zero is a special value; it will adjust the video to the
  /// output window/drawable (in windowed mode) or the entire screen.
  ///
  /// [scale] the scaling factor, or zero
  ///
  Future<void> setScale(double scale) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    if (!scale.isFinite || scale < 0 || scale > 3.4e38) {
      throw ArgumentError.value(scale);
    }
    await _vlcApi.setScale(scale, _textureId);
  }

  ///
  /// Get current video aspect ratio
  ///
  /// return the video aspect ratio or NULL if unspecified
  ///
  Future<String> getAspectRatio() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return '';
    return await _vlcApi.getAspectRatio(_textureId);
  }

  ///
  /// Set new video aspect ratio.
  ///
  /// [aspect] new video aspect-ratio or NULL to reset to default
  ///
  Future<void> setAspectRatio(String aspect) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    _validateText(aspect);
    await _vlcApi.setAspectRatio(aspect, _textureId);
  }

  ///
  /// Sets the speed of playback (1 being normal speed, 2 being twice as fast)
  ///
  /// [rate]
  ///
  Future<void> setRate(double rate) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    if (!rate.isFinite || rate <= 0 || rate > 3.4e38) {
      throw ArgumentError.value(rate);
    }
    await _vlcApi.setRate(rate, _textureId);
  }

  ///
  /// Get the current playback speed
  ///
  Future<double> getRate() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return 0.0;
    return await _vlcApi.getRate(_textureId);
  }

  ///
  /// Returns true if any media is playing
  ///
  Future<bool> isPlaying() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return false;
    return await _vlcApi.isPlaying(_textureId);
  }

  ///
  /// Returns true if any media is seekable
  ///
  Future<bool> isSeekable() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return false;
    return await _vlcApi.isSeekable(_textureId);
  }

  ///
  /// Pauses any playing media
  ///
  Future<void> pause() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    await _vlcApi.pause(_textureId);
  }

  ///
  /// Get player state.
  ///
  Future<VlcPlayerState> getPlayerState() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return VlcPlayerState.stopped;
    var i = await _vlcApi.getPlayerState(_textureId);
    return i >= 0 && i < VlcPlayerState.values.length
        ? VlcPlayerState.values[i]
        : VlcPlayerState.error;
  }

  ///
  /// Gets volume as integer
  ///
  Future<int> getVolume() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    return await _vlcApi.getVolume(_textureId);
  }

  ///
  /// Sets volume as integer
  /// [volume] Volume level passed as integer
  ///
  Future<int> setVolume(int volume) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    RangeError.checkValueInInterval(volume, 0, 200);
    return await _vlcApi.setVolume(volume, _textureId);
  }

  ///
  /// Gets the current movie time (in ms).
  /// return the movie time (in ms), or -1 if there is no media.
  ///
  Future<int> getTime() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    return await _vlcApi.getTime(_textureId);
  }

  ///
  /// Sets the movie time (in ms), if any media is being played.
  /// [time] Time in ms.
  /// return the movie time (in ms), or -1 if there is no media.
  ///
  Future<int> setTime(int time) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    return await _vlcApi.setTime(_timeMs(time), _textureId);
  }

  ///
  /// Gets the movie position.
  /// return the movie position, or -1 for any error.
  ///
  Future<double> getPosition() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    return await _vlcApi.getPosition(_textureId);
  }

  ///
  /// Sets the movie position.
  ///
  /// [pos]  movie position.
  ///
  Future<void> setPosition(double pos) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    await _vlcApi.setPosition(_position(pos), _textureId);
  }

  ///
  /// Gets current movie's length in ms.
  ///
  /// return the movie length (in ms), or -1 if there is no media.
  ///
  Future<int> getLength() async {
    await _ensureInitialized();
    if (_isNeedDisposed) return -1;
    return await _vlcApi.getLength(_textureId);
  }

  ///
  /// Add a slave (or subtitle) to the current media player.
  ///
  /// [type] Subtitle = 0,Audio = 1
  /// [uri] Uri of the slave(a valid RFC 2396 Uri)
  /// [path] a local path
  /// [select] True if this slave should be selected when it's loaded
  /// return true on success.
  ///
  Future<bool> addSlave({
    int type = 0,
    String uri = '',
    String path = '',
    bool select = true,
  }) async {
    if (uri.isEmpty && path.isEmpty) {
      throw ArgumentError('A media URI or path is required.');
    }
    await _ensureInitialized();
    if (_isNeedDisposed) return false;
    _validateSource(uri, path);
    RangeError.checkValueInInterval(type, 0, 1);
    return await _vlcApi.addSlave(type, uri, path, select, _textureId);
  }

  ///
  /// Set if, and how, the video title will be shown when media is played
  ///
  /// [position] see [VlcTitlePosition]
  /// [timeout] title display timeout in milliseconds
  ///
  Future<void> setVideoTitleDisplay(int position, int timeout) async {
    await _ensureInitialized();
    if (_isNeedDisposed) return;
    RangeError.checkValueInInterval(position, -1, 8);
    _index(timeout);
    await _vlcApi.setVideoTitleDisplay(position, timeout, _textureId);
  }

  final _recordStates = StreamController<VlcRecordingState>.broadcast();
  VlcRecordingState _recordingState = VlcRecordingState.idle;
  Completer<String?>? _recordReply;
  (int, int)? _deferredSize;
  String? _recordDirectory;
  Object? _recordingError;
  Object? get recordingError => _recordingError;
  String? _lastRecordingPath;
  VlcRecordingState get recordingState => _recordingState;
  Stream<VlcRecordingState> get onRecordingChanged => _recordStates.stream;
  String? get lastRecordingPath => _lastRecordingPath;
  bool get isRecording => _recordingState == VlcRecordingState.recording;
  bool get _recordingBusy =>
      isRecording ||
      _recordingState == VlcRecordingState.starting ||
      _recordingState == VlcRecordingState.stopping;

  void _recordState(VlcRecordingState state) {
    _recordingState = state;
    if (!_recordStates.isClosed) _recordStates.add(state);
    final size = _deferredSize;
    if (!_recordingBusy && size != null && !_isNeedDisposed) {
      _deferredSize = null;
      unawaited(
        setPhysicalBufferSize(size.$1, size.$2).catchError((
          Object e,
          StackTrace stack,
        ) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: e,
              stack: stack,
              library: 'vlc_flutter',
            ),
          );
        }),
      );
    }
  }

  void _recordFailure(Object error) {
    _recordingError = error;
    final pending = _recordReply;
    if (pending != null && !pending.isCompleted) pending.completeError(error);
    _recordState(VlcRecordingState.failed);
  }

  void _recordEvent(PlayerEvent event) {
    if (event.recording == null) return;
    final pending = _recordReply;
    if (event.recording!) {
      if (_recordingState == VlcRecordingState.starting &&
          pending != null &&
          !pending.isCompleted) {
        pending.complete(null);
      }
      return;
    }
    if (_recordingState == VlcRecordingState.stopping &&
        pending != null &&
        !pending.isCompleted) {
      pending.complete(event.recordPath);
    } else if (isRecording || _recordingState == VlcRecordingState.starting) {
      _recordFailure(StateError('Recording interrupted'));
    }
  }

  Future<String?> _requestRecording(
    bool enable,
    String directory,
    Duration timeout,
  ) async {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout);
    if (_recordReply != null || (enable ? _recordingBusy : !isRecording)) {
      throw StateError('Invalid recording transition from $_recordingState');
    }
    if (_isNeedDisposed) throw StateError('Player closed');
    _recordingError = null;
    if (enable) _lastRecordingPath = null;
    final reply = _recordReply = Completer<String?>();
    _recordState(
      enable ? VlcRecordingState.starting : VlcRecordingState.stopping,
    );
    var submitted = false;
    Future<String?> submit() async {
      final id = await _liveId();
      if (enable) {
        final folder = Directory(directory);
        if (!await folder.exists()) {
          throw FileSystemException(
            'Recording directory does not exist',
            directory,
          );
        }
        _recordDirectory = await folder.resolveSymbolicLinks();
      }
      if (_isNeedDisposed || _recordReply != reply || reply.isCompleted) {
        throw StateError('Request cancelled');
      }
      submitted = true;
      if (!await _vlcApi.setRecording(enable, directory, id)) {
        throw StateError('Recording request rejected');
      }
      return null;
    }

    try {
      final results = await Future.wait([
        reply.future,
        submit(),
      ], eagerError: true).timeout(timeout);
      if (!_recordingBusy || _isNeedDisposed) {
        throw StateError('Recording interrupted');
      }
      if (enable) {
        _recordState(VlcRecordingState.recording);
        return null;
      }
      final path = results.first;
      if (path == null || path.isEmpty) {
        throw StateError('No recording path returned');
      }
      final file = File(path);
      if (!file.isAbsolute ||
          await file.parent.resolveSymbolicLinks() != _recordDirectory ||
          await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() == 0) {
        throw FileSystemException('Invalid or empty recording', path);
      }
      if (_isNeedDisposed) throw StateError('Player closed');
      _lastRecordingPath = path;
      _recordState(VlcRecordingState.completed);
      return path;
    } catch (error) {
      final missingReply = !reply.isCompleted;
      if (_recordingState != VlcRecordingState.failed) _recordFailure(error);
      if (submitted &&
          !_isNeedDisposed &&
          (enable || missingReply || error is TimeoutException)) {
        unawaited(
          _vlcApi
              .setRecording(false, '', _textureId)
              .catchError((Object _) => false),
        );
      }
      rethrow;
    } finally {
      _recordReply = null;
    }
  }

  /// Completes after LibVLC reports recording started.
  Future<void> startRecording(
    String directory, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    _validateText(directory);
    if (directory.trim().isEmpty || !Directory(directory).isAbsolute) {
      throw ArgumentError.value(directory, 'directory');
    }
    await _requestRecording(true, directory, timeout);
  }

  /// Wait for the native stop event and a nonempty file in the requested directory.
  Future<String> stopRecording({
    Duration timeout = const Duration(seconds: 15),
  }) async => (await _requestRecording(false, '', timeout))!;

  @override
  VlcPlayerValue get value => _value;

  set value(VlcPlayerValue val) {
    if (_isNeedDisposed || _value == val) return;
    _value = val;
    notifyListeners();
  }

  void _changeState(VlcPlayerState playerState) {
    if (_isNeedDisposed || _value.state == playerState) return;
    value = _value.copyWith(state: playerState);
    _stateStreamController.add(playerState);
  }
}
