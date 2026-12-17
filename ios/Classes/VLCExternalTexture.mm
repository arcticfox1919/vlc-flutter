#import "VLCExternalTexture.h"
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#import <CoreImage/CoreImage.h>
#else
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES2/gl.h>
#import <OpenGLES/ES2/glext.h>
#import <dlfcn.h>
#endif
#include <atomic>
#include <mutex>
#include <new>
#include <vector>

namespace {
constexpr unsigned kPoolLimit = 4;
bool ValidSize(unsigned width, unsigned height) {
    return width && height && width <= 16384 && height <= 16384 && (uint64_t)width * height <= 16777216;
}
#if TARGET_OS_SIMULATOR
// One aligned write plane per LibVLC format. The display callback takes a
// snapshot before this plane is reused, including when playback is paused.
struct SimulatorPicture {
    __unsafe_unretained VLCExternalTexture *owner;
    unsigned width, height, pitch;
    void *pixels;
    ~SimulatorPicture() { free(pixels); }
};
#else
// Some LibVLC snapshots invoke swap/cleanup outside makeCurrent. Keep the
// adapter correct for either callback ordering and preserve the caller's context.
class ScopedCurrent {
    EAGLContext *__strong previous;
    bool ready;
public:
    explicit ScopedCurrent(EAGLContext *context)
        : previous(EAGLContext.currentContext), ready([EAGLContext setCurrentContext:context]) {}
    ~ScopedCurrent() { if (ready) [EAGLContext setCurrentContext:previous]; }
    explicit operator bool() const { return ready; }
};
#endif
int PublicState(libvlc_state_t state) {
    switch (state) {
        case libvlc_Opening: return 1;
        case libvlc_Playing: return 3;
        case libvlc_Paused: return 4;
        case libvlc_Stopped: case libvlc_Stopping: return 5;
        case libvlc_Error: return 7;
        default: return 0;
    }
}
}

@interface VLCExternalTexture () {
    dispatch_source_t _storageTimer;
    libvlc_instance_t *_vlc;
    libvlc_media_player_t *_player;
    struct libvlc_media_player_cbs _callbacks;
    __weak NSObject<FlutterTextureRegistry> *_registry;
    std::atomic<int64_t> _textureId;
    VlcReply _reply;
    CVPixelBufferPoolRef _pool;
    NSDictionary *_poolAux;
    CVPixelBufferRef _frontBuffer;
#if TARGET_OS_SIMULATOR
    CIContext *_imageContext;
    CIImage *_lastImage;
#else
    EAGLContext *_context;
    CVOpenGLESTextureCacheRef _cache;
    CVPixelBufferRef _renderBuffer;
    CVOpenGLESTextureRef _renderTexture;
    GLuint _framebuffer;
    GLuint _discardBuffer;
    bool _discardAllocated;
    std::mutex _windowMutex;
    libvlc_video_output_resize_cb _resize;
    void *_resizeOpaque;
#endif
    unsigned _width, _height;
    std::recursive_mutex _renderMutex;
    std::mutex _frontMutex;
    std::mutex _eventMutex;
    std::mutex _lifecycleMutex;
    unsigned _requestedWidth, _requestedHeight;
    std::atomic<bool> _active;
    std::atomic<bool> _closed;
    std::atomic<int> _state;
    std::mutex _callbackMutex;
    std::atomic<bool> _notificationPending;
    bool _background;
    bool _suspended; // Protected by _lifecycleMutex; render callbacks use _background.
    bool _resume;
    CFTimeInterval _lastPosition, _lastBuffering;
    libvlc_time_t _pendingTime;
    double _pendingPosition;
    bool _hasPosition;
}
- (void)sendType:(int)type integer:(int64_t)value integer2:(int64_t)value2 real:(double)real text:(const char * _Nullable)text;
- (void)flushPosition;
- (void)publishBuffer:(CVPixelBufferRef)buffer;
#if TARGET_OS_SIMULATOR
- (void)displayPicture:(const SimulatorPicture *)picture;
#else
- (bool)makeCurrent:(bool)enter;
- (bool)configure:(const libvlc_video_render_cfg_t *)cfg output:(libvlc_video_output_cfg_t *)out;
- (void)cleanupGL;
- (void)swap;
- (void)bindTarget;
- (void)setResize:(libvlc_video_output_resize_cb)resize opaque:(void *)opaque;
#endif
@end

static VLCExternalTexture *Texture(void *opaque) { return (__bridge VLCExternalTexture *)opaque; }
#if TARGET_OS_SIMULATOR
static unsigned SetupPicture(void **opaque, char *chroma, unsigned *width, unsigned *height,
                             unsigned *pitches, unsigned *lines) {
    VLCExternalTexture *owner = Texture(*opaque);
    if (ValidSize(*width, *height)) {
        unsigned pitch = (*width * 4 + 31) & ~31u;
        unsigned rows = (*height + 31) & ~31u;
        auto *picture = new (std::nothrow) SimulatorPicture{owner, *width, *height, pitch, nullptr};
        if (picture && posix_memalign(&picture->pixels, 32, (size_t)pitch * rows) == 0) {
            memcpy(chroma, "BGRA", 4);
            *pitches = pitch;
            *lines = rows;
            *opaque = picture;
            return 1;
        }
        delete picture;
    }
    [owner sendType:0x10a integer:0 integer2:0 real:0 text:"Cannot allocate simulator video frame"];
    return 0;
}
static void CleanupPicture(void *opaque) { delete static_cast<SimulatorPicture *>(opaque); }
static void *LockPicture(void *opaque, void **planes) {
    auto *picture = static_cast<SimulatorPicture *>(opaque);
    *planes = picture->pixels;
    return picture;
}
static void DisplayPicture(void *, void *id) {
    @autoreleasepool {
        auto *picture = static_cast<SimulatorPicture *>(id);
        [picture->owner displayPicture:picture];
    }
}
#else
static bool Setup(void **opaque, const libvlc_video_setup_device_cfg_t *, libvlc_video_setup_device_info_t *) {
    @autoreleasepool { return Texture(*opaque) != nil; }
}
static void Cleanup(void *opaque) { @autoreleasepool { [Texture(opaque) cleanupGL]; } }
static bool Current(void *opaque, bool enter) { @autoreleasepool { return [Texture(opaque) makeCurrent:enter]; } }
static bool Configure(void *opaque, const libvlc_video_render_cfg_t *cfg, libvlc_video_output_cfg_t *out) {
    @autoreleasepool { return [Texture(opaque) configure:cfg output:out]; }
}
static void Window(void *p, libvlc_video_output_resize_cb resize,
    libvlc_video_output_mouse_move_cb, libvlc_video_output_mouse_press_cb,
    libvlc_video_output_mouse_release_cb, void *opaque) {
    [Texture(p) setResize:resize opaque:opaque];
}
static void Swap(void *opaque) { @autoreleasepool { [Texture(opaque) swap]; } }
static void *GetProc(void *, const char *name) { return dlsym(RTLD_DEFAULT, name); }
#endif

@implementation VLCExternalTexture
- (int64_t)textureId { return _textureId.load(); }
- (void)setTextureId:(int64_t)textureId { _textureId = textureId; }

- (instancetype)initWithOptions:(NSArray<NSString *> *)options registry:(NSObject<FlutterTextureRegistry> *)registry reply:(VlcReply)reply {
    self = [super init];
    if (!self) return nil;
    _commands = dispatch_queue_create("xyz.bczl.vlc_flutter.player", DISPATCH_QUEUE_SERIAL);
    _registry = registry;
    _reply = reply;
    _active = true;
    _closed = false;
    _state = 0;
    _poolAux = @{(id)kCVPixelBufferPoolAllocationThresholdKey: @(kPoolLimit)};
    _notificationPending = false;
    _textureId = -1;
#if TARGET_OS_SIMULATOR
    _imageContext = [CIContext contextWithOptions:@{kCIContextCacheIntermediates: @NO}];
    if (!_imageContext) return nil;
#else
    _requestedWidth = _requestedHeight = 1;
    _context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    if (!_context) return nil;
#endif
    std::vector<const char *> args;
    for (NSString *option in options) args.push_back(option.UTF8String);
    _vlc = libvlc_new((int)args.size(), args.data());
    if (!_vlc) return nil;
    _callbacks = {};
    _callbacks.version = 0;
    _callbacks.on_media_changed = [](void *p, libvlc_media_t *) {
        VLCExternalTexture *t = Texture(p);
        if (t->_state.load() == 6 || t->_state.load() == 7) t->_state = 0;
        [Texture(p) sendType:0x100 integer:0 integer2:0 real:0 text:nullptr];
    };
    _callbacks.on_state_changed = [](void *p, libvlc_state_t state) {
        VLCExternalTexture *t = Texture(p);
        [t flushPosition];
        const int previous = t->_state.load();
        if ((state == libvlc_Stopping || state == libvlc_Stopped) && (previous == 6 || previous == 7)) return;
        t->_state = PublicState(state);
        int type = 0;
        switch (PublicState(state)) {
            case 1: type = 0x102; break;
            case 3: type = 0x104; break;
            case 4: type = 0x105; break;
            case 5: if (state == libvlc_Stopped) type = 0x106; break;
            case 7: type = 0x10a; break;
        }
        if (type) [t sendType:type integer:0 integer2:0 real:0 text:type == 0x10a ? "LibVLC could not play this media" : nullptr];
    };
    _callbacks.on_media_stopping = [](void *p, libvlc_media_t *, libvlc_stopping_reason_t reason) {
        VLCExternalTexture *t = Texture(p);
        if (reason == libvlc_stopping_reason_eos) { t->_state = 6; [t sendType:0x109 integer:0 integer2:0 real:0 text:nullptr]; }
        if (reason == libvlc_stopping_reason_error) { t->_state = 7; [t sendType:0x10a integer:0 integer2:0 real:0 text:"LibVLC playback failed"]; }
    };
    _callbacks.on_buffering_changed = [](void *p, float value) {
        VLCExternalTexture *t = Texture(p);
        std::lock_guard<std::mutex> lock(t->_eventMutex);
        CFTimeInterval now = CACurrentMediaTime();
        if (value == 0 || value == 1 || now - t->_lastBuffering >= 0.1) {
            t->_lastBuffering = now;
            [t sendType:0x103 integer:0 integer2:0 real:value * 100.0 text:nullptr];
        }
    };
    _callbacks.on_position_changed = [](void *p, libvlc_time_t time, double position) {
        VLCExternalTexture *t = Texture(p);
        {
            std::lock_guard<std::mutex> lock(t->_eventMutex);
            t->_pendingTime = time; t->_pendingPosition = position; t->_hasPosition = true;
            if (CACurrentMediaTime() - t->_lastPosition < 0.1) return;
        }
        [t flushPosition];
    };
    _callbacks.on_length_changed = [](void *p, libvlc_time_t length) {
        [Texture(p) sendType:0x111 integer:length < 0 ? -1 : length / 1000 integer2:0 real:0 text:nullptr];
    };
    _callbacks.on_capabilities_changed = [](void *p, libvlc_capability_t, libvlc_capability_t caps) {
        [Texture(p) sendType:0x10d integer:!!(caps & libvlc_capability_seek) integer2:0 real:0 text:nullptr];
        [Texture(p) sendType:0x10e integer:!!(caps & libvlc_capability_pause) integer2:0 real:0 text:nullptr];
    };
    _callbacks.on_recording_changed = [](void *p, bool value, const char *path) {
        VLCExternalTexture *texture = Texture(p);
        if (!value) dispatch_async(texture.commands, ^{ [texture watchRecordingDirectory:nil]; });
        [texture sendType:0x11e integer:value integer2:0 real:0 text:path];
    };
    _callbacks.on_vout_changed = [](void *p, unsigned count) {
        [Texture(p) sendType:0x112 integer:count integer2:0 real:0 text:nullptr];
    };
    _callbacks.on_track_list_changed = [](void *p, libvlc_list_action_t action, libvlc_track_type_t type, const char *id) {
        [Texture(p) sendType:action == libvlc_list_action_removed ? 0x115 : 0x114 integer:type integer2:0 real:0 text:id];
    };
    _callbacks.on_track_selection_changed = [](void *p, libvlc_track_type_t type, const char *, const char *id) {
        [Texture(p) sendType:0x116 integer:type integer2:0 real:0 text:id];
    };
    _player = libvlc_media_player_new(_vlc, &_callbacks, (__bridge void *)self);
#if TARGET_OS_SIMULATOR
    if (!_player) { [self close]; return nil; }
    // Apple's software GLES renderer cannot bind IOSurface pixel buffers.
    libvlc_video_set_callbacks(_player, LockPicture, nullptr, DisplayPicture, (__bridge void *)self);
    libvlc_video_set_format_callbacks(_player, SetupPicture, CleanupPicture);
#else
    if (!_player || !libvlc_video_set_output_callbacks(_player, libvlc_video_engine_gles2,
        Setup, Cleanup, Window, Configure, Swap, Current, GetProc, nullptr, nullptr, (__bridge void *)self)) {
        [self close];
        return nil;
    }
#endif
    // GLES rendering must be quiescent before iOS suspends the application.
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(background:) name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(foreground:) name:UIApplicationDidBecomeActiveNotification object:nil];
    return self;
}

- (libvlc_media_player_t *)player { return _player; }
- (int)publicState { return _state.load(); }
- (void)setMedia:(libvlc_media_t *)media {
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    _resume = false;
    libvlc_media_player_set_media(_player, media);
}
- (int)play {
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    // Starting a video output while inactive can issue forbidden GLES work.
    if (_suspended) { _resume = true; return 0; }
    return libvlc_media_player_play(_player);
}
- (void)pause {
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    _resume = false;
    libvlc_media_player_set_pause(_player, true);
}
- (int)stop {
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    _resume = false;
    int previous = _state.load();
    if (previous == 6 || previous == 7) {
        _state = 5;
        [self sendType:0x106 integer:0 integer2:0 real:0 text:nullptr];
    }
    return libvlc_media_player_stop_async(_player);
}

- (void)sendType:(int)type integer:(int64_t)value integer2:(int64_t)value2 real:(double)real text:(const char *)text {
    std::lock_guard<std::mutex> callbackLock(_callbackMutex);
    if (!_active.load() || _textureId < 0) return;
    VlcMessage *m = (VlcMessage *)calloc(1, sizeof(VlcMessage));
    m->player = _textureId; m->type = type;
    m->integer = value; m->integer2 = value2; m->real = real;
    m->text = text ? strdup(text) : nullptr;
    _reply(m);
}

- (void)flushPosition {
    std::lock_guard<std::mutex> lock(_eventMutex);
    if (!_hasPosition) return;
    _hasPosition = false; _lastPosition = CACurrentMediaTime();
    [self sendType:0x10b integer:_pendingTime < 0 ? -1 : _pendingTime / 1000 integer2:0 real:0 text:nullptr];
    [self sendType:0x10c integer:0 integer2:0 real:_pendingPosition text:nullptr];
}

- (bool)createPool {
    NSDictionary *attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey: @(_width), (id)kCVPixelBufferHeightKey: @(_height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
#if !TARGET_OS_SIMULATOR
        (id)kCVPixelBufferOpenGLESCompatibilityKey: @YES,
#endif
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    return CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, (__bridge CFDictionaryRef)attributes, &_pool) == kCVReturnSuccess;
}

- (void)publishBuffer:(CVPixelBufferRef)buffer {
    {
        std::lock_guard<std::mutex> frontLock(_frontMutex);
        if (_frontBuffer) CVPixelBufferRelease(_frontBuffer);
        _frontBuffer = CVPixelBufferRetain(buffer);
    }
    if (!_notificationPending.exchange(true)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_notificationPending = false;
            if (self->_active.load() && self->_textureId >= 0) [self->_registry textureFrameAvailable:self->_textureId];
        });
    }
}

- (CVPixelBufferRef)copyPixelBuffer {
    std::lock_guard<std::mutex> lock(_frontMutex);
    return _frontBuffer ? CVPixelBufferRetain(_frontBuffer) : nullptr;
}

#if TARGET_OS_SIMULATOR
// Keep the last decoded image independent of the LibVLC write plane so a
// paused resize can redraw without restarting playback or recording.
- (void)renderSimulatorImage {
    if (!_active.load() || _background || !_lastImage) return;
    CGSize source = _lastImage.extent.size;
    unsigned width = _requestedWidth ?: (unsigned)source.width;
    unsigned height = _requestedHeight ?: (unsigned)source.height;
    bool resized = !_pool || _width != width || _height != height;
    if (resized) {
        if (_pool) { CVPixelBufferPoolRelease(_pool); _pool = nullptr; }
        _width = width;
        _height = height;
        if (![self createPool]) {
            _state = 7;
            [self sendType:0x10a integer:0 integer2:0 real:0 text:"Cannot create simulator buffer pool"];
            return;
        }
    }

    CVPixelBufferRef buffer = nullptr;
    CVReturn status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
        kCFAllocatorDefault, _pool, (__bridge CFDictionaryRef)_poolAux, &buffer);
    if (status == kCVReturnWouldExceedAllocationThreshold) return;
    if (status != kCVReturnSuccess) {
        _state = 7;
        [self sendType:0x10a integer:0 integer2:0 real:0 text:"Cannot allocate simulator texture"];
        return;
    }

    CGFloat aspect = source.width / source.height;
    if (_scaleMode == 2) aspect = (CGFloat)width / height;
    if (_scaleMode == 3) aspect = 16.0 / 9.0;
    if (_scaleMode == 4) aspect = 4.0 / 3.0;
    CGFloat h = _scaleMode == 1 ? MAX(width / aspect, height) : MIN(width / aspect, height);
    if (_scaleMode == 5) h = source.height;
    CGFloat w = h * aspect;
    CGAffineTransform transform = CGAffineTransformMake(w / source.width, 0, 0, h / source.height,
                                                        (width - w) / 2, (height - h) / 2);
    CIImage *image = [_lastImage imageByApplyingTransform:transform];
    CIImage *background = [CIImage imageWithColor:CIColor.blackColor];
    CIImage *output = [[image imageByCompositingOverImage:background] imageByCroppingToRect:CGRectMake(0, 0, width, height)];
    [_imageContext render:output toCVPixelBuffer:buffer];
    [self publishBuffer:buffer];
    CVPixelBufferRelease(buffer);
    if (resized) [self sendType:0x200 integer:width integer2:height real:0 text:nullptr];
}

- (void)displayPicture:(const SimulatorPicture *)picture {
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    if (!_active.load() || _background) return;
    NSData *pixels = [NSData dataWithBytes:picture->pixels length:(size_t)picture->pitch * picture->height];
    _lastImage = [CIImage imageWithBitmapData:pixels bytesPerRow:picture->pitch
                                        size:CGSizeMake(picture->width, picture->height)
                                      format:kCIFormatBGRA8 colorSpace:nil];
    [self renderSimulatorImage];
}

- (void)setWidth:(unsigned)width height:(unsigned)height {
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    _requestedWidth = width;
    _requestedHeight = height;
    [self renderSimulatorImage];
}

- (void)setScaleMode:(NSInteger)mode {
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    _scaleMode = mode;
    [self renderSimulatorImage];
}
#else
- (bool)makeCurrent:(bool)enter {
    if (!enter) {
        [EAGLContext setCurrentContext:nil];
        _renderMutex.unlock();
        return true;
    }
    _renderMutex.lock();
    if (!_active.load() || _background || ![EAGLContext setCurrentContext:_context]) {
        _renderMutex.unlock();
        return false;
    }
    if (_framebuffer) [self bindTarget];
    return true;
}

- (void)releaseTarget {
    if (_renderTexture) { CFRelease(_renderTexture); _renderTexture = nullptr; }
    if (_renderBuffer) { CVPixelBufferRelease(_renderBuffer); _renderBuffer = nullptr; }
}

- (void)bindTarget {
    glBindFramebuffer(GL_FRAMEBUFFER, _framebuffer);
    if (!_renderBuffer && _pool) {
        CVReturn result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, _pool, (__bridge CFDictionaryRef)_poolAux, &_renderBuffer);
        if (result == kCVReturnWouldExceedAllocationThreshold) {
            CVOpenGLESTextureCacheFlush(_cache, 0);
            result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, _pool, (__bridge CFDictionaryRef)_poolAux, &_renderBuffer);
        }
        if (result == kCVReturnSuccess) {
            result = CVOpenGLESTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, _renderBuffer, nullptr,
                GL_TEXTURE_2D, GL_RGBA, _width, _height, GL_BGRA, GL_UNSIGNED_BYTE, 0, &_renderTexture);
        }
        if (result != kCVReturnSuccess) [self releaseTarget];
    }
    if (_renderTexture) {
        GLuint name = CVOpenGLESTextureGetName(_renderTexture);
        glBindTexture(GL_TEXTURE_2D, name);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, name, 0);
    } else {
        // Drop the frame under consumer backpressure instead of overwriting a
        // pixel buffer still retained by Flutter or allocating without a bound.
        if (!_discardAllocated) {
            glBindRenderbuffer(GL_RENDERBUFFER, _discardBuffer);
            glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8_OES, _width, _height);
            _discardAllocated = true;
        }
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, _discardBuffer);
    }
}

- (bool)configure:(const libvlc_video_render_cfg_t *)cfg output:(libvlc_video_output_cfg_t *)out {
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    if (!_active.load() || _background) return false;
    ScopedCurrent current(_context);
    if (!current) return false;
    if (!ValidSize(cfg->width, cfg->height)) return false;
    [self cleanupGL];
    [EAGLContext setCurrentContext:_context];
    _width = cfg->width; _height = cfg->height;
    if (![self createPool]) return false;
    if (CVOpenGLESTextureCacheCreate(kCFAllocatorDefault, nullptr, _context, nullptr, &_cache) != kCVReturnSuccess) return false;
    glGenFramebuffers(1, &_framebuffer);
    glGenRenderbuffers(1, &_discardBuffer);
    _discardAllocated = false;
    [self bindTarget];
    if (!_renderBuffer) {
        _state = 7;
        [self sendType:0x10a integer:0 integer2:0 real:0 text:"Could not create an IOSurface-backed GLES texture"];
        return false;
    }
    out->u.opengl_format = GL_RGBA;
    out->full_range = true;
    out->colorspace = libvlc_video_colorspace_BT709;
    out->primaries = libvlc_video_primaries_BT709;
    out->transfer = libvlc_video_transfer_func_SRGB;
    out->orientation = libvlc_video_orient_top_left;
    [self sendType:0x200 integer:_width integer2:_height real:0 text:nullptr];
    const bool complete = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    if (!complete) {
        _state = 7;
        [self sendType:0x10a integer:0 integer2:0 real:0 text:"LibVLC GLES framebuffer is incomplete"];
    }
    return complete;
}

- (void)swap {
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    if (!_active.load() || _background || !_renderBuffer) return;
    ScopedCurrent current(_context);
    if (!current) return;
    // Flutter consumes the IOSurface on a different Metal device/queue. Its
    // public texture API accepts no GLES fence, so complete writes before handoff.
    glFinish();
    [self publishBuffer:_renderBuffer];
    [self releaseTarget];
    [self bindTarget];
}

- (void)setWidth:(unsigned)width height:(unsigned)height {
    std::lock_guard<std::mutex> lock(_windowMutex);
    _requestedWidth = width; _requestedHeight = height;
    if (_resize) _resize(_resizeOpaque, width, height);
}

- (void)setResize:(libvlc_video_output_resize_cb)resize opaque:(void *)opaque {
    std::lock_guard<std::mutex> lock(_windowMutex);
    _resize = resize; _resizeOpaque = opaque;
    if (_resize) _resize(_resizeOpaque, _requestedWidth, _requestedHeight);
}

- (void)cleanupGL {
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    if (!_context) return;
    ScopedCurrent current(_context);
    if (!current) return;
    if (!_background) glFinish();
    [self releaseTarget];
    if (_framebuffer) {
        if (!_background) glDeleteFramebuffers(1, &_framebuffer);
        _framebuffer = 0;
    }
    if (_discardBuffer) {
        if (!_background) glDeleteRenderbuffers(1, &_discardBuffer);
        _discardBuffer = 0;
    }
    if (_cache) { CFRelease(_cache); _cache = nullptr; }
    if (_pool) { CVPixelBufferPoolRelease(_pool); _pool = nullptr; }
}

#endif

- (void)background:(NSNotification *)note {
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    if (_suspended || _closed.load()) return;
    _suspended = true;
    _resume = _player && (libvlc_media_player_is_playing(_player) || _state.load() == 1);
    if (_player) libvlc_media_player_set_pause(_player, true);
    std::lock_guard<std::recursive_mutex> lock(_renderMutex);
    _background = true;
#if !TARGET_OS_SIMULATOR
    ScopedCurrent current(_context);
    if (current) glFinish();
#endif
}
- (void)foreground:(NSNotification *)note {
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    if (!_suspended || _closed.load()) return;
    _suspended = false;
    { std::lock_guard<std::recursive_mutex> lock(_renderMutex); _background = false; }
    // play also handles a request deferred before a native output was started.
    if (_player && _resume) {
        if (libvlc_media_player_play(_player) < 0) {
            _state = 7;
            [self sendType:0x10a integer:0 integer2:0 real:0 text:"LibVLC could not resume playback"];
        }
    }
    _resume = false;
}

// The player queue owns the timer, including cancellation during teardown.
- (void)watchRecordingDirectory:(NSString *)directory {
    if (_storageTimer) {
        dispatch_source_cancel(_storageTimer);
        _storageTimer = nil;
    }
    if (!directory || _closed.load()) return;
    _storageTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _commands);
    dispatch_source_set_timer(_storageTimer, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                              2 * NSEC_PER_SEC, NSEC_PER_SEC / 4);
    __weak VLCExternalTexture *weakSelf = self;
    dispatch_source_set_event_handler(_storageTimer, ^{
        VLCExternalTexture *texture = weakSelf;
        if (!texture || texture->_closed.load()) return;
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfFileSystemForPath:directory error:nullptr];
        if ([attrs[NSFileSystemFreeSize] unsignedLongLongValue] <= 8ULL * 1024 * 1024) {
            [texture watchRecordingDirectory:nil];
            [texture sendType:0x201 integer:0 integer2:0 real:0 text:"Recording storage unavailable or low"];
            libvlc_media_player_record(texture.player, false, nullptr);
        }
    });
    dispatch_resume(_storageTimer);
}

- (void)invalidate {
    std::lock_guard<std::mutex> lock(_callbackMutex);
    _active = false;
}
- (void)close {
    if (_closed.exchange(true)) return;
    [self watchRecordingDirectory:nil];
    [self invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    std::lock_guard<std::mutex> lifecycle(_lifecycleMutex);
    if (_player) {
        libvlc_media_player_stop_async(_player);
        libvlc_media_player_release(_player); // joins video callbacks before freeing their opaque object
        _player = nullptr;
    }
#if TARGET_OS_SIMULATOR
    _lastImage = nil;
    if (_pool) { CVPixelBufferPoolRelease(_pool); _pool = nullptr; }
#else
    [self cleanupGL];
#endif
    {
        std::lock_guard<std::mutex> lock(_frontMutex);
        if (_frontBuffer) { CVPixelBufferRelease(_frontBuffer); _frontBuffer = nullptr; }
    }
    if (_vlc) { libvlc_release(_vlc); _vlc = nullptr; }
}
- (void)dealloc { [self close]; }
@end
