`sample.mp4` contains a synthetic FFmpeg test pattern. The checked-in clip was
re-encoded with AVFoundation at 15 fps with a maximum keyframe interval of 15
frames and frame reordering disabled. Recording begins after playback starts,
so a four-second recording needs a sync sample beyond the first frame to play
back in a fresh decoder.

To generate an equivalent fixture with FFmpeg, run

```sh
ffmpeg -f lavfi -i testsrc2=size=320x180:rate=15 -t 10 -an \
  -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 15 -sc_threshold 0 -bf 0 \
  -movflags +faststart sample.mp4
```

No third-party video content is included. The test uses a local file so network availability cannot mask JNI, FFI, decoder, or texture failures.
