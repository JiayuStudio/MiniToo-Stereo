#import "PairClock.h"
#import "PairLatency.h"
// Keep A2DP's playout buffers alive between calibration and the first song.
// This client sends only zeros. It never opens a microphone or a tap.
static OSStatus idleFrames(AudioDeviceID d, const AudioTimeStamp *now, const AudioBufferList *in,
                            const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    if (out) for(UInt32 i=0;i<out->mNumberBuffers;i++) {
        AudioBuffer *b=&out->mBuffers[i];
        if(b->mData) memset(b->mData,0,b->mDataByteSize);
    }
    return noErr;
}
@implementation PairClock {
    AudioDeviceID _devices[2];
    AudioDeviceIOProcID _clients[2];
}
- (BOOL)hold:(AudioDeviceID)device {
    // Hold only the two output transports. The aggregate must have a new IOProc
    // on every pass so verification sees changes to the subdevice latency.
    PairLatency *p=[PairLatency currentLeftUID:nil rightUID:nil error:NULL];
    if (!p || !device || p.device!=device) { [self stop]; return NO; }
    if (_clients[0] && _clients[1] && _devices[0]==p.leftDevice && _devices[1]==p.rightDevice) return YES;
    [self stop];
    for(int i=0;i<2;i++) {
        PairLatency *q=[PairLatency currentLeftUID:p.leftUID rightUID:p.rightUID error:NULL];
        _devices[i]=i?p.rightDevice:p.leftDevice;
        if(!q || q.device!=device || q.leftDevice!=p.leftDevice || q.rightDevice!=p.rightDevice ||
           AudioDeviceCreateIOProcID(_devices[i],idleFrames,NULL,&_clients[i]) ||
           AudioDeviceStart(_devices[i],_clients[i])) {
            [self stop]; return NO;
        }
    }
    return YES;
}
- (void)stop {
    for(int i=0;i<2;i++) if(_clients[i]) {
        AudioDeviceStop(_devices[i],_clients[i]);
        AudioDeviceDestroyIOProcID(_devices[i],_clients[i]);
        _clients[i]=NULL; _devices[i]=0;
    }
}
- (void)dealloc { [self stop]; }
@end
