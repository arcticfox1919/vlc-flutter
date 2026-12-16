`sample.mp4` is a synthetic FFmpeg test pattern generated for this repository:

```sh
ffmpeg -f lavfi -i testsrc2=size=320x180:rate=15 -t 10 -an \
  -c:v libx264 -preset veryfast -pix_fmt yuv420p -movflags +faststart sample.mp4
```

No third-party video content is included. The test uses a local file so network availability cannot mask JNI, FFI, decoder, or texture failures.
