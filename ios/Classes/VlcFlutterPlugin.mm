#import "VlcFlutterPlugin.h"
#import "VLCExternalTexture.h"
#import "VlcFlutterBridge.h"
#import <CoreImage/CoreImage.h>
#include <atomic>
#include <mutex>
#include <stdexcept>

static std::mutex enginesMutex;
static NSMutableDictionary<NSNumber *, VlcFlutterPlugin *> *engines;

@interface VlcFlutterPlugin () {
    NSObject<FlutterPluginRegistrar> *_registrar;
    dispatch_queue_t _commands;
    NSMutableDictionary<NSNumber *, VLCExternalTexture *> *_players;
    NSMutableDictionary<NSNumber *, VLCExternalTexture *> *_registeredTextures; // Main-thread confined.
    std::atomic<bool> _detached;
    std::mutex _callbackMutex;
}
- (void)submit:(VlcRequest)request text:(NSString *)text text2:(NSString *)text2 reply:(VlcReply)reply;
@end

static void Reply(VlcReply callback, VlcMessage message, const char *text) {
    VlcMessage *copy = (VlcMessage *)malloc(sizeof(VlcMessage));
    *copy = message;
    copy->text = text ? strdup(text) : nullptr;
    callback(copy);
}

void vlc_flutter_message_free(VlcMessage *message) {
    if (!message) return;
    free((void *)message->text);
    free(message);
}

void vlc_flutter_submit(int64_t engine, const VlcRequest *input, VlcReply reply) {
    if (!input || !reply) return;
    VlcRequest request = *input;
    NSString *text = input->text ? [NSString stringWithUTF8String:input->text] : @"";
    NSString *text2 = input->text2 ? [NSString stringWithUTF8String:input->text2] : @"";
    VlcFlutterPlugin *plugin;
    { std::lock_guard<std::mutex> lock(enginesMutex); plugin = engines[@(engine)]; }
    if (!plugin) {
        VlcMessage message = {}; message.request = request.request; message.status = 1;
        Reply(reply, message, "Flutter engine has detached or the plugin is not registered");
        return;
    }
    request.text = nullptr; request.text2 = nullptr;
    [plugin submit:request text:text ?: @"" text2:text2 ?: @"" reply:reply];
}

static void Check(int result, const char *message) {
    if (result < 0) throw std::runtime_error(message);
}
static int64_t Milliseconds(libvlc_time_t time) { return time < 0 ? -1 : time / 1000; }

static NSString *StringOrEmpty(const char *s) {
    return s ? ([NSString stringWithUTF8String:s] ?: @"") : @"";
}

static NSString *JSON(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nullptr];
    if (!data) throw std::runtime_error("Could not serialize media data");
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *Tracks(libvlc_media_player_t *mp, libvlc_track_type_t kind) {
    NSMutableArray *rows = [NSMutableArray array];
    auto *list = libvlc_media_player_get_tracklist(mp, kind, false);
    if (!list) return @"[]";
    for (size_t i = 0; i < libvlc_media_tracklist_count(list); i++) {
        auto *t = libvlc_media_tracklist_at(list, i);
        NSMutableDictionary *row = [@{@"id":StringOrEmpty(t->psz_id), @"name":StringOrEmpty(t->psz_name),
            @"language":StringOrEmpty(t->psz_language), @"selected":@(t->selected), @"bitrate":@(t->i_bitrate)} mutableCopy];
        if (kind == libvlc_track_video && t->u.video) {
            auto *v = t->u.video;
            row[@"width"] = @(v->i_width); row[@"height"] = @(v->i_height);
            row[@"fpsNum"] = @(v->i_frame_rate_num); row[@"fpsDen"] = @(v->i_frame_rate_den);
        } else if (kind == libvlc_track_audio && t->u.audio) {
            row[@"channels"] = @(t->u.audio->i_channels); row[@"sampleRate"] = @(t->u.audio->i_rate);
        }
        [rows addObject:row];
    }
    libvlc_media_tracklist_delete(list);
    return JSON(rows);
}

static void SaveSnapshot(VLCExternalTexture *texture, NSString *path) {
    CVPixelBufferRef pixel = [texture copyPixelBuffer];
    if (!pixel) throw std::runtime_error("Frame unavailable");
    CIImage *image = [CIImage imageWithCVPixelBuffer:pixel];
    CVPixelBufferRelease(pixel);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    BOOL ok = [[CIContext contextWithOptions:nil] writePNGRepresentationOfImage:image
        toURL:[NSURL fileURLWithPath:path] format:kCIFormatRGBA8 colorSpace:space options:@{} error:nullptr];
    CGColorSpaceRelease(space);
    if (!ok) throw std::runtime_error("Could not save frame");
}

@implementation VlcFlutterPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    VlcFlutterPlugin *instance = [[self alloc] init];
    instance->_registrar = registrar;
    instance->_commands = dispatch_queue_create("xyz.bczl.vlc_flutter.commands", DISPATCH_QUEUE_SERIAL);
    instance->_players = [NSMutableDictionary dictionary];
    instance->_registeredTextures = [NSMutableDictionary dictionary];
    instance->_detached = false;
    { std::lock_guard<std::mutex> lock(enginesMutex);
      if (!engines) engines = [NSMutableDictionary dictionary];
      engines[@(registrar.engineIdentifier)] = instance;
    }
    // Publishing is required for Flutter to invoke detachFromEngineForRegistrar.
    [registrar publish:instance];
}

- (void)detachFromEngineForRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    { std::lock_guard<std::mutex> lock(_callbackMutex); _detached = true; }
    { std::lock_guard<std::mutex> lock(enginesMutex); [engines removeObjectForKey:@(registrar.engineIdentifier)]; }
    for (VLCExternalTexture *texture in _registeredTextures.allValues) [texture invalidate];
    for (NSNumber *texture in _registeredTextures) [registrar.textures unregisterTexture:texture.longLongValue];
    [_registeredTextures removeAllObjects];
    dispatch_async(_commands, ^{
        for (VLCExternalTexture *player in self->_players.allValues) dispatch_sync(player.commands, ^{ [player close]; });
        [self->_players removeAllObjects];
    });
}

- (void)removePlayer:(NSNumber *)key {
    VLCExternalTexture *texture = _players[key];
    if (!texture) return;
    dispatch_sync(texture.commands, ^{ [texture close]; });
    [_players removeObjectForKey:key];
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (self->_registeredTextures[key] != nil) {
            [self->_registrar.textures unregisterTexture:key.longLongValue];
            [self->_registeredTextures removeObjectForKey:key];
        }
    });
}

- (void)applyScale:(VLCExternalTexture *)texture {
    libvlc_media_player_t *mp = texture.player;
    NSInteger mode = texture.scaleMode;
    CGSize size = texture.displaySize;
    const char *aspect = nullptr;
    NSString *fill = [NSString stringWithFormat:@"%.0f:%.0f", size.width, size.height];
    if (mode == 2 && size.width > 0 && size.height > 0) aspect = fill.UTF8String;
    else if (mode == 3) aspect = "16:9";
    else if (mode == 4) aspect = "4:3";
    libvlc_video_set_aspect_ratio(mp, aspect);
    libvlc_video_set_scale(mp, mode == 5 ? 1.f : 0.f);
    libvlc_video_set_display_fit(mp, mode == 1 ? libvlc_video_fit_larger : mode == 5 ? libvlc_video_fit_none : libvlc_video_fit_smaller);
}

- (void)setSource:(VLCExternalTexture *)texture uri:(NSString *)uri path:(NSString *)path options:(NSArray<NSString *> *)options {
    if (uri.length == 0 && path.length == 0) throw std::runtime_error("A media URI or path is required");
    libvlc_media_t *media = uri.length ? libvlc_media_new_location(uri.UTF8String) : libvlc_media_new_path(path.UTF8String);
    if (!media) throw std::runtime_error("LibVLC could not create the media");
    // The default Matroska demuxer can yield black VP9 frames when a WebM
    // contains an additional alpha block. Keep explicit caller options last.
    NSString *file = uri.length ? [NSURL URLWithString:uri].path : path;
    if ([file.pathExtension.lowercaseString isEqualToString:@"webm"]) {
        libvlc_media_add_option(media, ":demux=avformat");
    }
    for (NSString *option in options) libvlc_media_add_option(media, option.UTF8String);
    [texture setMedia:media];
    libvlc_media_release(media);
}

- (void)submit:(VlcRequest)request text:(NSString *)text text2:(NSString *)text2 reply:(VlcReply)reply {
    dispatch_async(_commands, ^{
        NSNumber *key = @(request.player);
        VLCExternalTexture *texture = self->_players[key];
        dispatch_block_t run = ^{
        @autoreleasepool {
            if (self->_detached.load()) return; // The Dart isolate may already be gone.
            VlcMessage result = {}; result.request = request.request; result.player = request.player;
            NSString *replyText = nil;
            try {

                libvlc_media_player_t *mp = texture.player;
                if (!texture && request.operation != VLC_CREATE && request.operation != VLC_RELEASE && request.operation != VLC_DISPOSE)
                    throw std::runtime_error("Unknown or disposed player");
                switch (request.operation) {
                    case VLC_CREATE: {
                        NSError *error = nil;
                        id options = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:&error];
                        if (![options isKindOfClass:NSArray.class]) throw std::runtime_error("Invalid LibVLC options");
                        for (id option in options) if (![option isKindOfClass:NSString.class]) throw std::runtime_error("Invalid LibVLC option");
                        VLCExternalTexture *created = [[VLCExternalTexture alloc] initWithOptions:options registry:self->_registrar.textures reply:reply];
                        if (!created) throw std::runtime_error("LibVLC texture initialization failed");
                        __block int64_t id = -1;
                        dispatch_sync(dispatch_get_main_queue(), ^{
                            if (!self->_detached.load()) {
                                id = [self->_registrar.textures registerTexture:created];
                                created.textureId = id;
                                self->_registeredTextures[@(id)] = created;
                            }
                        });
                        if (id < 0) { [created close]; throw std::runtime_error("Flutter engine has detached"); }
                        self->_players[@(id)] = created;
                        result.integer = id;
                        break;
                    }
                    case VLC_DISPOSE: [self removePlayer:key]; break;
                    case VLC_RELEASE:
                        for (NSNumber *id in self->_players.allKeys) [self removePlayer:id];
                        break;
                    case VLC_SIZE:
                        if (request.integer <= 0 || request.integer2 <= 0 || request.integer > 16384 || request.integer2 > 16384 || request.integer * request.integer2 > 16777216)
                            throw std::runtime_error("Invalid texture dimensions");
                        texture.displaySize = CGSizeMake(request.integer, request.integer2);
                        [texture setWidth:(unsigned)request.integer height:(unsigned)request.integer2];
                        if (texture.scaleMode == 2) [self applyScale:texture];
                        break;
                    case VLC_SOURCE: [self setSource:texture uri:text path:text2 options:nil]; break;
                    case VLC_SET_VIDEO_SCALE:
                        if (request.integer < 0 || request.integer > 5) throw std::runtime_error("Invalid video scale");
                        texture.scaleMode = request.integer; [self applyScale:texture]; break;
                    case VLC_GET_VIDEO_SCALE: result.integer = texture.scaleMode; break;
                    case VLC_PLAY:
                        if (text.length || text2.length) [self setSource:texture uri:text path:text2 options:nil];
                        Check([texture play], "LibVLC could not start playback"); break;
                    case VLC_STOP: Check([texture stop], "LibVLC could not stop playback"); break;
                    case VLC_GET_SCALE: result.real = libvlc_video_get_scale(mp); break;
                    case VLC_SET_SCALE: libvlc_video_set_scale(mp, (float)request.real); break;
                    case VLC_GET_ASPECT: {
                        char *aspect = libvlc_video_get_aspect_ratio(mp);
                        replyText = aspect ? [NSString stringWithUTF8String:aspect] : @"";
                        free(aspect); break;
                    }
                    case VLC_SET_ASPECT: libvlc_video_set_aspect_ratio(mp, text.length ? text.UTF8String : nullptr); break;
                    case VLC_SET_RATE: Check(libvlc_media_player_set_rate(mp, (float)request.real), "Invalid playback rate"); break;
                    case VLC_GET_RATE: result.real = libvlc_media_player_get_rate(mp); break;
                    case VLC_IS_PLAYING: result.integer = libvlc_media_player_is_playing(mp); break;
                    case VLC_IS_SEEKABLE: result.integer = libvlc_media_player_is_seekable(mp); break;
                    case VLC_PAUSE: [texture pause]; break;
                    case VLC_STATE: result.integer = texture.publicState; break;
                    case VLC_GET_VOLUME: result.integer = libvlc_audio_get_volume(mp); break;
                    case VLC_SET_VOLUME: result.integer = libvlc_audio_set_volume(mp, (int)request.integer); break;
                    case VLC_GET_TIME: result.integer = Milliseconds(libvlc_media_player_get_time(mp)); break;
                    case VLC_SET_TIME:
                        if (request.integer < 0 || request.integer > INT64_MAX / 1000) throw std::runtime_error("Invalid playback time");
                        Check(libvlc_media_player_set_time(mp, request.integer * 1000, false), "Media is not seekable");
                        result.integer = request.integer; break;
                    case VLC_GET_POSITION: result.real = libvlc_media_player_get_position(mp); break;
                    case VLC_SET_POSITION: Check(libvlc_media_player_set_position(mp, request.real, false), "Media is not seekable"); break;
                    case VLC_LENGTH: result.integer = Milliseconds(libvlc_media_player_get_length(mp)); break;
                    case VLC_SLAVE: {
                        if (request.integer < 0 || request.integer > 1 || (!text.length && !text2.length)) throw std::runtime_error("Invalid slave media");
                        NSString *uri = text.length ? text : [NSURL fileURLWithPath:text2].absoluteString;
                        result.integer = libvlc_media_player_add_slave(mp, request.integer == 0 ? libvlc_media_slave_type_subtitle : libvlc_media_slave_type_audio,
                            uri.UTF8String, request.integer2 != 0) == 0;
                        break;
                    }
                    case VLC_TITLE: libvlc_media_player_set_video_title_display(mp, (libvlc_position_t)request.integer, (unsigned)request.integer2); break;
                    case VLC_SET_RECORDING: {
                        BOOL enable = request.integer != 0;
                        if (enable) {
                            BOOL directory = NO;
                            NSFileManager *fs = NSFileManager.defaultManager;
                            if (!text.isAbsolutePath || ![fs fileExistsAtPath:text isDirectory:&directory] || !directory ||
                                ![fs isWritableFileAtPath:text] ||
                                [[fs attributesOfFileSystemForPath:text error:nullptr][NSFileSystemFreeSize] unsignedLongLongValue] <= 8ULL * 1024 * 1024)
                                throw std::runtime_error("Recording directory unavailable or full");
                            if (!libvlc_media_player_is_playing(mp)) throw std::runtime_error("Playback is not running");
                        }
                        libvlc_media_player_record(mp, enable, enable ? text.UTF8String : nullptr);
                        [texture watchRecordingDirectory:enable ? text : nil];
                        result.integer = true;
                        break;
                    }
                    case VLC_TRACKS: replyText = Tracks(mp, (libvlc_track_type_t)request.integer); break;
                    case VLC_SELECT_TRACK: {
                        auto *track = libvlc_media_player_get_track_from_id(mp, text.UTF8String);
                        if (track) {
                            libvlc_media_player_select_track(mp, track);
                            libvlc_media_track_release(track);
                            result.integer = true;
                        }
                        break;
                    }
                    case VLC_SELECT_TRACKS: libvlc_media_player_select_tracks_by_ids(mp, (libvlc_track_type_t)request.integer, text.UTF8String); break;
                    case VLC_UNSELECT_TRACKS: libvlc_media_player_unselect_track_type(mp, (libvlc_track_type_t)request.integer); break;
                    case VLC_GET_AUDIO_DELAY: result.integer = libvlc_audio_get_delay(mp); break;
                    case VLC_SET_AUDIO_DELAY: result.integer = libvlc_audio_set_delay(mp, request.integer) == 0; break;
                    case VLC_GET_SUBTITLE_DELAY: result.integer = libvlc_video_get_spu_delay(mp); break;
                    case VLC_SET_SUBTITLE_DELAY: result.integer = libvlc_video_set_spu_delay(mp, request.integer) == 0; break;
                    case VLC_GET_CHAPTER: result.integer = libvlc_media_player_get_chapter(mp); break;
                    case VLC_SET_CHAPTER: libvlc_media_player_set_chapter(mp, (int)request.integer); break;
                    case VLC_NEXT_CHAPTER: libvlc_media_player_next_chapter(mp); break;
                    case VLC_PREVIOUS_CHAPTER: libvlc_media_player_previous_chapter(mp); break;
                    case VLC_GET_TITLE: result.integer = libvlc_media_player_get_title(mp); break;
                    case VLC_SET_TITLE: libvlc_media_player_set_title(mp, (int)request.integer); break;
                    case VLC_NAVIGATE: libvlc_media_player_navigate(mp, (libvlc_navigate_mode_t)request.integer); break;
                    case VLC_GET_TELETEXT: result.integer = libvlc_video_get_teletext(mp); break;
                    case VLC_SET_TELETEXT: libvlc_video_set_teletext(mp, (int)request.integer); break;
                    case VLC_GET_TELETEXT_TRANSPARENCY: result.integer = libvlc_video_get_teletext_transparency(mp); break;
                    case VLC_SET_TELETEXT_TRANSPARENCY: libvlc_video_set_teletext_transparency(mp, request.integer != 0); break;
                    case VLC_METADATA: {
                        if (request.integer < 0 || request.integer > 24) throw std::runtime_error("Invalid metadata key");
                        auto *media = libvlc_media_player_get_media(mp);
                        if (media) {
                            char *value = libvlc_media_get_meta(media, (libvlc_meta_t)request.integer);
                            replyText = StringOrEmpty(value);
                            libvlc_free(value);
                            libvlc_media_release(media);
                        }
                        break;
                    }
                    case VLC_STATISTICS: {
                        auto *media = libvlc_media_player_get_media(mp);
                        if (!media) break;
                        libvlc_media_stats_t s = {};
                        bool available = libvlc_media_get_stats(media, &s);
                        libvlc_media_release(media);
                        if (available) replyText = JSON(@{@"readBytes":@(s.i_read_bytes), @"inputBitrate":@(s.f_input_bitrate),
                            @"demuxReadBytes":@(s.i_demux_read_bytes), @"demuxBitrate":@(s.f_demux_bitrate),
                            @"demuxCorrupted":@(s.i_demux_corrupted), @"demuxDiscontinuity":@(s.i_demux_discontinuity),
                            @"decodedVideo":@(s.i_decoded_video), @"decodedAudio":@(s.i_decoded_audio),
                            @"displayedPictures":@(s.i_displayed_pictures), @"lostPictures":@(s.i_lost_pictures)});
                        break;
                    }
                    case VLC_EQUALIZER_PRESETS: {
                        NSMutableArray *names = [NSMutableArray array];
                        for (unsigned i = 0; i < libvlc_audio_equalizer_get_preset_count(); i++)
                            [names addObject:StringOrEmpty(libvlc_audio_equalizer_get_preset_name(i))];
                        replyText = JSON(names);
                        break;
                    }
                    case VLC_SET_EQUALIZER_PRESET: {
                        if (request.integer < -1 || request.integer >= (int64_t)libvlc_audio_equalizer_get_preset_count())
                            throw std::runtime_error("Invalid preset");
                        auto *eq = request.integer < 0 ? nullptr : libvlc_audio_equalizer_new_from_preset((unsigned)request.integer);
                        if (request.integer >= 0 && !eq) throw std::runtime_error("Could not create equalizer");
                        result.integer = libvlc_media_player_set_equalizer(mp, eq) == 0;
                        if (eq) libvlc_audio_equalizer_release(eq);
                        break;
                    }
                    case VLC_OPEN_MEDIA: {
                        NSDictionary *spec = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nullptr];
                        if (![spec isKindOfClass:NSDictionary.class] || ![spec[@"uri"] isKindOfClass:NSString.class] ||
                            ![spec[@"path"] isKindOfClass:NSString.class] || ![spec[@"options"] isKindOfClass:NSArray.class])
                            throw std::runtime_error("Invalid source");
                        for (id option in spec[@"options"]) if (![option isKindOfClass:NSString.class])
                            throw std::runtime_error("Invalid media option");
                        [self setSource:texture uri:spec[@"uri"] path:spec[@"path"] options:spec[@"options"]];
                        if (request.integer) Check([texture play], "Playback failed");
                        break;
                    }
                    case VLC_SNAPSHOT: SaveSnapshot(texture, text); break;
                    case VLC_SEEK_FAST: Check(libvlc_media_player_set_time(mp, request.integer * 1000, true), "Seek failed"); break;
                    case VLC_SEEK_POSITION_FAST: Check(libvlc_media_player_set_position(mp, request.real, true), "Seek failed"); break;
                    default: throw std::runtime_error("Unknown native operation");
                }
            } catch (const std::exception &error) {
                result.status = 1;
                replyText = [NSString stringWithUTF8String:error.what()];
            }
            std::lock_guard<std::mutex> callbackLock(self->_callbackMutex);
            if (!self->_detached.load()) Reply(reply, result, replyText.UTF8String);
        }
        };
        if (texture && request.operation > VLC_RELEASE) dispatch_async(texture.commands, run);
        else run();
    });
}
@end
