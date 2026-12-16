# LibVLC loads its Java classes from native code.
-keep class org.videolan.libvlc.** { *; }
-keep class xyz.bczl.vlc_flutter.VLCPlayerApiRegistrar { *; }
-keep class xyz.bczl.vlc_flutter.VlcPlayerEventsApiRegistrar { *; }
