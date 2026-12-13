#import "Bridge.h"
#import <MobileVLCKit/MobileVLCKit.h>
// Use the decoder's video snapshot API, not a screenshot of the UIKit view.
void LVSnapshot(id player, NSString *path) {
    [(VLCMediaPlayer *)player saveVideoSnapshotAt:path withWidth:640 andHeight:0];
}

// Legacy VLCMedia statistics are available in MobileVLCKit 3.x.
// -1 means unavailable; a missing statistic is not evidence of a stalled stream.
NSInteger LVDecodedFrames(id player) {
    VLCMedia *media = [(VLCMediaPlayer *)player media];
    if (!media || ![media respondsToSelector:@selector(stats)]) return -1;
    NSDictionary *stats = [media stats];
    NSNumber *count = stats[@"decodedVideo"];
    return [count isKindOfClass:[NSNumber class]] ? count.integerValue : -1;
}
