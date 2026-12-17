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

The alpha fixtures contain four equal-width bands. The outer bands are
transparent. The inner bands are opaque black and red. The test composites
over blue and checks each color. Regenerate from the repository root in a
clean output directory, or move the previous fixtures aside first.

```sh
ffmpeg -f lavfi -i 'color=black@0:s=160x90:r=10:d=5,format=yuva420p,drawbox=x=40:y=0:w=40:h=90:color=black@1:t=fill:replace=1,drawbox=x=80:y=0:w=40:h=90:color=red@1:t=fill:replace=1' \
  -pix_fmt yuva420p -c:v libvpx-vp9 -auto-alt-ref 0 example/integration_test/fixtures/alpha.webm
tool/pack_alpha.sh example/integration_test/fixtures/alpha.webm example/integration_test/fixtures/alpha.mp4
```
