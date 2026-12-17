part of 'player.dart';

enum VlcTransparency {
  /// Show the texture as supplied by VLC.
  none,

  /// Remove black (including black foreground details) from the decoded video.
  blackKey,

  /// Color on the left, grayscale alpha on the right. Requires Impeller.
  sideBySide,
}

/// Displays the native external texture on Android and iOS.
class VlcPlayerView extends StatefulWidget {
  const VlcPlayerView({
    super.key,
    required this.controller,
    this.transparency = VlcTransparency.none,
  });
  final VlcPlayerController controller;
  final VlcTransparency transparency;

  @override
  State<VlcPlayerView> createState() => _VlcPlayerViewState();
}

class _VlcPlayerViewState extends State<VlcPlayerView> {
  int _width = 0;
  int _height = 0;
  ui.FragmentShader? _shader;
  Object? _shaderError;

  @override
  void initState() {
    super.initState();
    if (widget.transparency == VlcTransparency.sideBySide) _loadShader();
  }

  Future<void> _loadShader() async {
    try {
      if (!ui.ImageFilter.isShaderFilterSupported) {
        throw UnsupportedError('Side-by-side alpha requires Impeller.');
      }
      final program = await ui.FragmentProgram.fromAsset(
        'packages/vlc_flutter/shaders/vlc_alpha.frag',
      );
      if (mounted && _shader == null) {
        setState(() => _shader = program.fragmentShader());
      }
    } catch (error) {
      if (mounted) setState(() => _shaderError = error);
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  Widget _video(int id) {
    final texture = Texture(textureId: id);
    switch (widget.transparency) {
      case VlcTransparency.none:
        return texture;
      case VlcTransparency.blackKey:
        // Fade very dark compression noise, leave normal colors unchanged.
        return ColorFiltered(
          // dart format off
          colorFilter: const ColorFilter.matrix([
            1, 0, 0, 0,   0,
            0, 1, 0, 0,   0,
            0, 0, 1, 0,   0,
            8, 8, 8, 0, -48,
          ]),
          // dart format on
          child: texture,
        );
      case VlcTransparency.sideBySide:
        if (_shaderError != null) throw _shaderError!;
        if (_shader == null) return const SizedBox.expand();
        return ImageFiltered(
          imageFilter: ui.ImageFilter.shader(_shader!),
          child: texture,
        );
    }
  }

  @override
  void didUpdateWidget(covariant VlcPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transparency != widget.transparency &&
        widget.transparency == VlcTransparency.sideBySide &&
        _shader == null) {
      _loadShader();
    }
    if (oldWidget.controller != widget.controller) {
      _width = 0;
      _height = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ratio = View.of(context).devicePixelRatio;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth.isFinite &&
            constraints.maxHeight.isFinite &&
            constraints.maxWidth > 0 &&
            constraints.maxHeight > 0) {
          final planes = widget.transparency == VlcTransparency.sideBySide
              ? 2
              : 1;
          var width = (constraints.maxWidth * ratio * planes).round().clamp(
            1,
            16384,
          );
          var height = (constraints.maxHeight * ratio).round().clamp(1, 16384);
          if (width * height > _maxTexturePixels) {
            final factor = math.sqrt(_maxTexturePixels / (width * height));
            width = (width * factor).floor();
            height = (height * factor).floor();
          }
          if (width != _width || height != _height) {
            _width = width;
            _height = height;
            final controller = widget.controller;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted ||
                  widget.controller != controller ||
                  width != _width ||
                  height != _height) {
                return;
              }
              unawaited(
                controller.setPhysicalBufferSize(width, height).catchError((
                  Object error,
                  StackTrace stack,
                ) {
                  if (mounted &&
                      controller == widget.controller &&
                      width == _width &&
                      height == _height) {
                    _width = _height = 0;
                  }
                  FlutterError.reportError(
                    FlutterErrorDetails(
                      exception: error,
                      stack: stack,
                      library: 'vlc_flutter',
                    ),
                  );
                }),
              );
            });
          }
        }
        return FutureBuilder<int>(
          key: ObjectKey(widget.controller),
          future: widget.controller.textureId,
          builder: (context, snapshot) => snapshot.hasData
              ? _video(snapshot.data!)
              : const SizedBox.expand(),
        );
      },
    );
  }
}
