part of 'player.dart';

/// Displays the native external texture on Android and iOS.
class VlcPlayerView extends StatefulWidget {
  const VlcPlayerView({super.key, required this.controller});
  final VlcPlayerController controller;

  @override
  State<VlcPlayerView> createState() => _VlcPlayerViewState();
}

class _VlcPlayerViewState extends State<VlcPlayerView> {
  int _width = 0;
  int _height = 0;

  @override
  void didUpdateWidget(covariant VlcPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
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
          var width = (constraints.maxWidth * ratio).round().clamp(1, 16384);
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
              ? Texture(textureId: snapshot.data!)
              : const SizedBox.expand(),
        );
      },
    );
  }
}
