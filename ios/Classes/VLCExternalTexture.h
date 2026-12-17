#import <Flutter/Flutter.h>
#import <Foundation/Foundation.h>
#import <VLCKit/vlc/vlc.h>
#import "VlcFlutterBridge.h"

NS_ASSUME_NONNULL_BEGIN

/// Flutter imports IOSurface-backed buffers with Metal. Devices use LibVLC
/// GLES output, while the simulator gets BGRA frames from LibVLC in memory.
@interface VLCExternalTexture : NSObject <FlutterTexture>
@property(nonatomic, readonly) libvlc_media_player_t *player;
@property(nonatomic) int64_t textureId;
@property(nonatomic, strong, readonly) dispatch_queue_t commands;
@property(nonatomic) NSInteger scaleMode;
@property(nonatomic) CGSize displaySize;
@property(nonatomic, readonly) int publicState;
- (void)setMedia:(libvlc_media_t *)media;
- (int)play;
- (void)pause;
- (int)stop;
- (nullable instancetype)initWithOptions:(NSArray<NSString *> *)options
                               registry:(NSObject<FlutterTextureRegistry> *)registry
                                  reply:(VlcReply)reply;
- (void)setWidth:(unsigned)width height:(unsigned)height;
- (void)watchRecordingDirectory:(nullable NSString *)directory;
- (void)invalidate;
- (void)close;
@end
NS_ASSUME_NONNULL_END
