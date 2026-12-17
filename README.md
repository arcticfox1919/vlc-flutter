# vlc_flutter

Native LibVLC 4 playback for Flutter on Android and iOS. The Dart controller API is shared; each platform provides its own external texture adapter.

## Requirements

| Component | Version |
| --- | --- |
| Flutter | **3.50.2 stable or later**; `.fvmrc` pins development to 3.50.2 |
| Dart language | 3.12 or later; Flutter 3.50.2 includes Dart 3.14.2 |
| Android | API 24+, JDK 17+, AGP 9.3.1 / Gradle 9.5 in the example |
| iOS | iOS 15+, Xcode and CocoaPods |
| Android native package | `org.videolan.android:libvlc-all:4.0.0-eap29` |
| Apple native package | `VLCKit 4.0.0a26` from CocoaPods |

LibVLC 4 is still a development release. These published Android and Apple packages are pinned prereleases and contain different snapshots of the 4.x core. They do not require building VLC yourself. The common Dart contract normalizes state values, buffering percentages, and times in **milliseconds**; the Apple C API uses microseconds internally. Desktop playback is not implemented yet.

## Usage

```dart
import 'package:vlc_flutter/vlc_flutter.dart';

final controller = VlcPlayerController();

// Put this widget in a bounded layout on either mobile platform.
final video = AspectRatio(
  aspectRatio: 16 / 9,
  child: VlcPlayerView(controller: controller),
);

await controller.play(uri: 'https://example.com/video.mp4');
// Or: await controller.play(path: localFile.path);
await controller.pause();
await controller.setTime(1500); // milliseconds
await controller.play();

final subscription = controller.onEvent.listen((event) {
  if (event.error != null) print(event.error);
});

await subscription.cancel();
await controller.close(); // Await native teardown, including pending creation.
// In State.dispose(), controller.dispose() starts the same teardown synchronously.
```

Create controllers on their Flutter engine's root isolate. Native work is dispatched off the UI thread; keep the isolate alive until `close()` finishes.

Initialization errors propagate through `textureId` and are exposed in `controller.value.error`. Cancel application-owned stream subscriptions when disposing the view. Unknown native event types map to `VlcEventType.unknown`. Use the string IDs from `getTracks` for selection. The Android SDK can supply legacy numeric IDs in track events.

The widget rounds logical dimensions using its own Flutter view's device pixel ratio and sends physical dimensions only when they change. Call `setPhysicalBufferSize` when managing the texture yourself, or pass an explicit `devicePixelRatio` to `setBufferSize`.

Android applications need the `INTERNET` manifest permission for network playback. Use application-accessible files and recording directories; storage access follows the host application's platform permissions. On iOS, use HTTPS or configure the host application's App Transport Security policy for its required sources.

### Assets and network streams

Declare the file in your app's Flutter assets. The controller copies it to a private temporary file, preserves its extension and removes it on `close()`. For an SDP session the RTP sender must also be running. Referenced files in a playlist are not extracted automatically.

```dart
await controller.playAsset('assets/rtp.sdp');
// Alternatively, prepare the asset without starting playback.
await controller.playAsset('assets/intro.mp4', autoplay: false);
await controller.play();
```

For compatibility, `play`, `setDataSource` and `openMedia` also resolve a missing relative file under `assets/` through Flutter's root bundle. Prefer `playAsset` for arbitrary asset keys or a custom `AssetBundle`.

Use `play(uri: 'rtmps://host/live/stream')` for an RTMPS **playback** URL. An ingest URL or publishing key cannot serve as a playback source. The controller connects VLC's RTMP client to a per-source IPv4 loopback listener. Dart establishes the remote TLS connection using the platform trust store and the specified port (443 by default). The RTMP handshake originates from the loopback URL, so servers that require an exact original `tcUrl` may reject playback. Switching sources or closing the controller releases the listener.

Show a spinner while `controller.value.state` is `VlcPlayerState.opening` or `VlcPlayerState.buffering`. Subscribe to `onEvent` for `timeChanged` in milliseconds. If native time events pause for 350 ms during playback, the controller samples the player clock until events resume. Polling stops when paused or when the last subscriber cancels.

### Transparent video

Choose a mode on `VlcPlayerView`. The default is `VlcTransparency.none`. These modes affect the displayed texture only. Recordings and snapshots retain the source or native frame.

* `VlcTransparency.blackKey` removes black and fades near-black pixels. Use this directly with a WebM that decodes against black. It also removes black foreground details.
* `VlcTransparency.sideBySide` preserves black details and partial opacity on Impeller. The mobile VLC outputs do not reliably expose the WebM alpha plane. Pack a VP9 WebM once with `tool/pack_alpha.sh input.webm output.mp4` using FFmpeg with libvpx and libx264. The script places color and grayscale alpha in the same frame. Use the original video's aspect ratio in Flutter.

```dart
final view = VlcPlayerView(
  controller: controller,
  transparency: VlcTransparency.sideBySide,
);
await controller.playAsset('assets/output.mp4');
```

Android uses software decoding for files with a `.webm` extension to avoid a VLC 4 hardware surface crash. iOS selects the AVFormat demuxer for those files.

## Migrating from vlcplayer.dart

Import `package:vlc_flutter/vlc_flutter.dart`. Use `VlcPlayerView(controller: controller)` with a `VlcPlayerController`. This is a breaking release. The old entry point and aliases have been removed.

| Previous name | Current name |
| --- | --- |
| `VLCController`, `VLCVideoWidget` | `VlcPlayerController`, `VlcPlayerView` |
| `VLCValue`, `VLCState` | `VlcPlayerValue`, `VlcPlayerState` |
| `VLCEvent`, `EventType` | `VlcPlayerEvent`, `VlcEventType` |
| `VLCTrack`, `VLCTrackType` | `VlcTrack`, `VlcTrackType` |
| `VLCStatistics`, `VLCMetadata` | `VlcMediaStats`, `VlcMetadata` |
| `VLCRecordingState`, `VLCNavigation` | `VlcRecordingState`, `VlcNavigation` |
| `ScaleType`, `Position` | `VlcScaleType`, `VlcTitlePosition` |

Enum values now use lowerCamelCase, including `VlcPlayerState.idle` (formerly `NothingSpecial`), `VlcPlayerState.playing` and `VlcScaleType.bestFit`. Native indices are unchanged. Migrate any stored enum names before calling `values.byName`. Consume typed events via `controller.onEvent` instead of constructing events from maps. The extension is now called `VlcMediaControls`. Ordinary method calls on the controller stay the same.

## Shared media controls

Import `package:vlc_flutter/vlc_flutter.dart` for the controller, extension methods and typed results. Queries depend on the active media, installed modules and device capabilities. Track and statistics queries are most useful after playback starts.

| Feature | Dart API |
| --- | --- |
| Per-source options | `openMedia(uri: ..., options: [':network-caching=1000'], autoplay: true)` or `openMedia(path: ...)` |
| Audio, video and subtitles | `getTracks`, `getSelectedTracks`, `selectTrack`, `selectTracks`, `unselectTracks` |
| Video | `getVideoSize()` returns the selected track's encoded dimensions. `VlcEventType.videoSizeChanged` carries the render dimensions. `takeSnapshot()` returns PNG bytes of the output without Flutter overlays. |
| Audio | `setMuted`, `isMuted`, `getEqualizerPresets`, `setEqualizerPreset` (null disables). Mute saves and restores volume, with a fallback of 100. |
| Synchronization | `getAudioDelay`, `setAudioDelay`, `getSubtitleDelay`, `setSubtitleDelay` use signed Dart durations with microsecond precision. |
| Media information | `getMetadata(VlcMetadata.title)`, `getStatistics()` return null when unavailable. Statistics include read bytes, input and demux rates, decoded audio/video, displayed and lost pictures. |
| Navigation | `seekFast(Duration)`, `seekPositionFast(0.5)`, `getTitle`, `setTitle`, `getChapter`, `setChapter`, `nextChapter`, `previousChapter`, `navigate` |
| Teletext | `getTeletext`, `setTeletext`, `getTeletextTransparency`, `setTeletextTransparency` |

Use only trusted VLC arguments and media options. Apply your app's network and local-file access rules before passing user-provided sources to the controller. Pass exactly one source to `openMedia`. The existing `play()` method without arguments resumes the current media.

```dart
final tracks = await controller.getTracks(VlcTrackType.audio);
if (tracks.isNotEmpty) await controller.selectTrack(tracks.first.id);
await controller.setSubtitleDelay(const Duration(milliseconds: -150));
final stats = await controller.getStatistics();
final png = await controller.takeSnapshot();
```

Snapshots use Android PixelCopy or iOS Core Image, with a temporary PNG in the application cache. They require a rendered frame and incur a separate copy and encoding cost. Avoid calling them in a frame loop. The physical texture budget is 16,777,216 pixels with a maximum side of 16,384. The widget scales oversized requests down. Explicit oversized requests fail.

## Recording a live stream

Start after the player reaches `VlcPlayerState.playing`. Supply an existing, writable, absolute directory inside the app's storage. LibVLC chooses the filename and container. Input and muxer support vary by stream and platform.

```dart
// Call once playback is running.
await controller.startRecording(directory.path);

// Later, when the user finishes recording.
final savedPath = await controller.stopRecording();
```

- `startRecording` waits for native confirmation (10 seconds by default). `stopRecording` waits for the native end event (15 seconds by default) and verifies a nonempty regular file in the requested directory. Both accept a `timeout`. An invalid directory argument throws. Replace `startRecord` and `stopRecord` with `startRecording` and `stopRecording`. Handle failures with `try` and `catch`.
- Read `recordingState`, `isRecording`, `recordingError` and `lastRecordingPath`, or subscribe to `onRecordingChanged`. The raw `VlcEventType.recordChanged` event may arrive before the file check completes. A nonempty file still needs decoding to verify its contents.
- Finish recording before switching sources or closing the player. `stop()` finalizes an active recording first. `close()` and `dispose()` release resources immediately and can interrupt recording. A timeout triggers best-effort cleanup.
- Android confirms start when VLC accepts the request. It watches a separate recording directory for the file writer to close, then moves the nonempty recording into the requested folder. Interrupted captures can leave a partial file in a `vlc-capture-*` subdirectory.
- Both adapters check storage at startup and every two seconds while recording, reserving 8 MiB for finalization. The check cannot prevent sudden exhaustion. A low-space event marks recording failed while allowing playback to continue.
- A recording uses the current player input. During recording the widget can change layout while the native texture retains its dimensions. Only the last requested resize is applied after recording. An OS surface loss, background suspension, network failure or player shutdown can still interrupt the stream. Continuous background recording is outside this contract.

Run the device recording test from `example` with `flutter test integration_test/recording_test.dart -d <device-id>`. It checks a snapshot, resizes during recording and reopens the file in a new player to verify decoded frames. The default input is the bundled video. Add `--dart-define=VLC_TEST_STREAM=<url>` for a controlled live video stream with frequent keyframes. Avoid putting credentials in test URLs.

## Native calls and video buffers

- **Android:** Pigeon Native Interop and JNIgen bind the Kotlin host directly. Generated Flutter API callbacks deliver events. LibVLC renders to Flutter's `SurfaceProducer`, which uses ImageReader / HardwareBuffer on supported Android devices. A replacement Surface is requested when ImageReader dimensions change. VLC owns native crop/scale/subtitle composition; this can add a GPU pass before the Flutter import.
- **iOS** uses ffigen bindings to a small C control ABI. `NativeCallable.listener` delivers replies and events. VLCKit provides the LibVLC symbols. On physical devices, LibVLC's GLES output callbacks render into IOSurface-backed BGRA pixel buffers that Flutter imports as Metal textures.
- **iOS Simulator** uses LibVLC memory callbacks because the simulator's software GLES renderer rejects IOSurface textures with Core Video error `-6683`. Core Image scales the decoded BGRA frame into a Metal-compatible buffer and can redraw the last frame during a paused resize. This path copies pixels on the CPU and is compiled only for the simulator.

Video frames stay native. Both iOS renderers bound the pixel buffer pool, retain published buffers, drop frames under consumer backpressure, and coalesce frame notifications. On a physical device the plugin avoids CPU pixel copies. The handoff still requires a GPU render/conversion pass and `glFinish` because Flutter's public pixel-buffer texture API does not accept a GLES fence. Both paths output SDR BGRA without HDR passthrough.

Device codecs and drivers can introduce additional transfers. Older Android versions and unsupported HardwareBuffer configurations use Flutter's SurfaceTexture fallback. “No CPU pixel copy in this plugin” is not a guarantee of end-to-end zero-copy or a measured performance result. iOS GPU output and lifecycle behavior require Xcode/device validation; Linux builds cannot validate the Apple implementation.

With the pinned Android LibVLC preview, replacing an active Surface through AWindow's track unselect/reselect path can prematurely end video-only media or leave native stop waiting indefinitely. The adapter fully stops the old output **before** detaching its Surface, then restores playback position and paused/playing state on the replacement. Unchanged sizes and unchanged Surfaces skip this work. Actual replacement can briefly rebuffer and restart nonseekable streams. The controller defers requested resizes throughout recording. Each player has its own command lock or serial queue. The Apple FFI bridge expires pending commands after 30 seconds.

The iOS implementation defers playback requests while inactive and clears automatic resume when the caller pauses, stops, or changes media. Validate GPU output and application lifecycle behavior on a physical device.

## Code generation and validation

Generated files are checked in. They must be regenerated from the schema and header, never hand edited:

```sh
flutter pub get
dart run tool/generate_schema.dart
# Compile the new Kotlin schema before JNIgen inspects its bytecode:
cd example/android
./gradlew :vlc_flutter:compileReleaseKotlin
cd ../..
dart run tool/pigeon/api_jnigen_config.dart
dart run ffigen --config tool/ffigen/vlc_bridge.yaml
dart format lib test pigeons tool example/lib example/integration_test
flutter analyze
flutter test
```

JNIgen needs an Android SDK, JDK and compiled release classes. FFIgen needs libclang. `dart run pigeon --input pigeons/api.dart` also runs the configured JNI generator once native classes exist. The generator versions are pinned in `pubspec.yaml` for reproducible builds.

Run the deterministic native playback test on an Android emulator or iOS simulator:

```sh
cd example
flutter test integration_test/playback_test.dart -d <device-id>
flutter test integration_test/recording_test.dart -d <device-id>
flutter test integration_test/http_playback_test.dart -d <device-id>
flutter test integration_test/sdp_test.dart -d <device-id>
flutter test integration_test/transparency_test.dart -d <device-id>
```

The fixture is a generated 10-second, 320x180, 15 fps H.264 test pattern with a keyframe every second. See the [fixture instructions](example/integration_test/fixtures/README.md). The playback test checks native events, decoded pixels, seeking, paused and playing texture resizes, subsequent playback progress, and teardown. Use `flutter drive --driver=test_driver/integration_test.dart --target=integration_test/playback_test.dart -d <device-id>` from `example` to export the validated video screenshots into `build/screenshots`. Real-device profiling is required before making performance claims.

The HTTP and SDP tests use local servers. The SDP test requires loopback UDP ports 25002 and 25003. To test RTMPS, run the playback test with `--dart-define=VLC_TEST_RTMPS=<url>` using a trusted, non-secret URL with a moving, colorful test pattern.

Build the Android release example with `flutter build apk --release` from `example`. Allow Flutter to regenerate plugin registration for release mode. Using `--no-pub` after integration tests can leave a reference to the debug-only integration test plugin.

## References

- [Flutter SDK archive](https://docs.flutter.dev/install/archive)
- [Pigeon Native Interop guide](https://pub.dev/packages/pigeon)
- [Flutter SurfaceProducer migration](https://docs.flutter.dev/release/breaking-changes/android-surface-plugins)
- [LibVLC GPU output API](https://videolan.videolan.me/vlc/master/group__libvlc__media__player.html)
- [Published Android LibVLC 4 preview](https://central.sonatype.com/artifact/org.videolan.android/libvlc-all/4.0.0-eap29)
- [VLCKit CocoaPods package](https://cocoapods.org/pods/VLCKit)
- [Apple OpenGL / Metal texture interoperability](https://developer.apple.com/documentation/metal/mixing-metal-and-opengl-rendering-in-a-view)
