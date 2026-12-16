#import "AcousticProbe.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioHardwareService.h>
#import <stdatomic.h>
#import <math.h>
#import <unistd.h>

static const UInt32 globalScope = kAudioObjectPropertyScopeGlobal;
static const UInt32 inputScope = kAudioObjectPropertyScopeInput;
static const UInt32 outputScope = kAudioObjectPropertyScopeOutput;
static BOOL readValue20(AudioObjectID d, UInt32 key, UInt32 scope, void *v, UInt32 size) {
    AudioObjectPropertyAddress a = {key,scope,0};
    UInt32 n = size;
    return d && !AudioObjectGetPropertyData(d,&a,0,NULL,&n,v) && n == size;
}
static UInt32 deviceWord(AudioObjectID d, UInt32 key) {
    UInt32 v=0;
    readValue20(d,key,globalScope,&v,sizeof(v));
    return v;
}
static BOOL probeIssue(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"MiniToo.Measurement" code:1
                                       userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
static BOOL floatInput(AudioDeviceID device, double *rate) {
    AudioStreamBasicDescription format = {0};
    if (!readValue20(device,kAudioDevicePropertyStreamFormat,inputScope,&format,sizeof(format)) ||
        format.mFormatID != kAudioFormatLinearPCM || format.mBitsPerChannel != 32 ||
        !(format.mFormatFlags & kAudioFormatFlagIsFloat) || !format.mChannelsPerFrame ||
        !(format.mSampleRate >= 32000 && format.mSampleRate <= 96000)) return NO;
    *rate = format.mSampleRate;
    return YES;
}
// Never open a MiniToo microphone. It would switch the output into the call profile.
static AudioDeviceID builtInInput(double *rate) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,0};
    UInt32 bytes=0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&bytes) || !bytes || bytes>65536) return 0;
    NSMutableData *list=[NSMutableData dataWithLength:bytes];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&bytes,list.mutableBytes)) return 0;
    const AudioDeviceID *ids=list.bytes;
    for (unsigned i=0; i<bytes/sizeof(AudioDeviceID); i++) {
        AudioDeviceID d=ids[i];
        if (deviceWord(d,kAudioDevicePropertyTransportType)==kAudioDeviceTransportTypeBuiltIn &&
            deviceWord(d,kAudioDevicePropertyDeviceIsAlive) && floatInput(d,rate)) return d;
    }
    return 0;
}
static BOOL outputReady(PairLatency *p) {
    if (deviceWord(kAudioObjectSystemObject,kAudioHardwarePropertyDefaultOutputDevice)!=p.device) return NO;
    for (int i=0;i<2;i++) {
        AudioDeviceID d=i?p.rightDevice:p.leftDevice;
        UInt32 muted=1;
        Float32 v=0;
        if (!deviceWord(d,kAudioDevicePropertyDeviceIsAlive) ||
            !readValue20(d,kAudioDevicePropertyMute,outputScope,&muted,sizeof(muted)) || muted ||
            !readValue20(d,kAudioHardwareServiceDeviceProperty_VirtualMainVolume,outputScope,&v,sizeof(v)) ||
            !(v>0 && v<=1)) return NO;
    }
    return YES;
}
typedef struct {
    float *mic, *reference;
    size_t capacity, frames;
    UInt32 lane[2];
    _Atomic(size_t) captured, sent;
    _Atomic(bool) bad;
    _Atomic(bool) *cancel;
} ProbeIO;

static OSStatus recordProbe(AudioDeviceID d, const AudioTimeStamp *now, const AudioBufferList *in,
                            const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    ProbeIO *p=ctx;
    if (!in || !in->mNumberBuffers || atomic_load(p->cancel)) return noErr;
    const AudioBuffer *b=&in->mBuffers[0];
    if (!b->mData || !b->mNumberChannels) return noErr;
    size_t pos=atomic_load_explicit(&p->captured,memory_order_relaxed);
    size_t n=MIN(p->capacity-pos,b->mDataByteSize/(sizeof(float)*b->mNumberChannels));
    const float *src=b->mData;
    for (size_t i=0;i<n;i++) p->mic[pos+i]=src[i*b->mNumberChannels];
    atomic_store_explicit(&p->captured,pos+n,memory_order_release);
    return noErr;
}
static OSStatus emitProbe(AudioDeviceID d, const AudioTimeStamp *now, const AudioBufferList *in,
                          const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    ProbeIO *p=ctx;
    if (!out) return noErr;
    UInt32 channels=0, frames=0;
    for (UInt32 k=0;k<out->mNumberBuffers;k++) {
        AudioBuffer *b=&out->mBuffers[k];
        if (b->mData) memset(b->mData,0,b->mDataByteSize);
        UInt32 count=b->mNumberChannels?b->mDataByteSize/(sizeof(float)*b->mNumberChannels):0;
        if (!b->mData || !count || (k && count!=frames)) atomic_store(&p->bad,true);
        frames=count;
        channels+=b->mNumberChannels;
    }
    if (channels!=4) atomic_store(&p->bad,true);
    if (atomic_load(p->cancel) || atomic_load(&p->bad)) return noErr;
    size_t pos=atomic_load_explicit(&p->sent,memory_order_relaxed);
    size_t n=MIN(p->frames-pos,frames);
    UInt32 base=1;
    for (UInt32 k=0;k<out->mNumberBuffers;k++) {
        AudioBuffer *b=&out->mBuffers[k];
        for (int side=0;side<2;side++) {
            UInt32 lane=p->lane[side];
            if (lane<base || lane>=base+b->mNumberChannels) continue;
            float *dst=(float *)b->mData+(lane-base);
            for (size_t f=0;f<n;f++) dst[f*b->mNumberChannels]=p->reference[2*(pos+f)+side];
        }
        base+=b->mNumberChannels;
    }
    atomic_store_explicit(&p->sent,pos+n,memory_order_release);
    return noErr;
}

@implementation AcousticProbe {
    _Atomic(bool) _cancelled;
}
- (instancetype)init {
    if ((self=[super init])) atomic_init(&_cancelled,false);
    return self;
}
- (void)cancel { atomic_store(&_cancelled,true); }
- (BOOL)cancelled { return atomic_load(&_cancelled); }
- (BOOL)measure:(PairLatency *)p peak:(float)amp result:(AcousticEstimate *)result error:(NSError **)error {
    *result=(AcousticEstimate){.status=AcousticInvalid};
    if (self.cancelled || !outputReady(p)) return probeIssue(error,@"双箱已静音或输出已切换");
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]!=AVAuthorizationStatusAuthorized)
        return probeIssue(error,@"麦克风未获授权，保留原设置");
    if (!(amp>0 && amp<=.12f)) return probeIssue(error,@"校准声电平无效");
    double rate=0;
    AudioDeviceID input=builtInInput(&rate);
    if (!input) return probeIssue(error,@"找不到 Mac 内置麦克风");
    ProbeIO io={.cancel=&_cancelled};
    atomic_init(&io.captured,0); atomic_init(&io.sent,0); atomic_init(&io.bad,false);
    io.frames=AcousticFrameCount(p.sampleRate);
    if (!io.frames || io.frames>400000 ||
        !readValue20(p.device,kAudioDevicePropertyPreferredChannelsForStereo,outputScope,io.lane,sizeof(io.lane)) ||
        !((io.lane[0]==1 && io.lane[1]==3)||(io.lane[0]==3 && io.lane[1]==1)))
        return probeIssue(error,@"声道分配已变化");
    io.capacity=(size_t)ceil(rate*(io.frames/p.sampleRate+2.4));
    io.mic=calloc(io.capacity,sizeof(float));
    io.reference=calloc(2*io.frames,sizeof(float));
    AudioDeviceIOProcID inputID=NULL, outputID=NULL;
    BOOL listening=NO, playing=NO;
    NSString *failure=nil;
    if (!io.mic || !io.reference || !AcousticGenerate(io.reference,io.frames,p.sampleRate)) {
        failure=@"无法生成校准声"; goto done;
    }
    for (size_t i=0;i<2*io.frames;i++) io.reference[i]*=amp;
    if (AudioDeviceCreateIOProcID(input,recordProbe,&io,&inputID) ||
        AudioDeviceCreateIOProcID(p.device,emitProbe,&io,&outputID)) {
        failure=@"无法准备校准通道"; goto done;
    }
    if (self.cancelled || !outputReady(p) || AudioDeviceStart(input,inputID)) {
        failure=@"麦克风未就绪或输出已变化"; goto done;
    }
    listening=YES;
    for (int i=0;i<80 && atomic_load(&io.captured)<rate*.075 && !self.cancelled;i++) usleep(10000);
    if (!atomic_load(&io.captured) || self.cancelled || !outputReady(p) ||
        [PairLatency currentLeftUID:p.leftUID rightUID:p.rightUID error:nil].device!=p.device ||
        AudioDeviceStart(p.device,outputID)) { failure=@"麦克风或双箱输出未就绪"; goto done; }
    playing=YES;
    for (int i=0,tail=0; i<275; i++) {
        if (self.cancelled || !outputReady(p) || atomic_load(&io.bad)) { failure=@"校时中止，播放状态已变化"; break; }
        if (atomic_load(&io.sent)==io.frames && ++tail>42) break;
        usleep(20000);
    }
    if (atomic_load(&io.sent)!=io.frames && !failure) failure=@"校准声播放未完成";
done:
    if (playing) AudioDeviceStop(p.device,outputID);
    if (listening) AudioDeviceStop(input,inputID);
    if (outputID) AudioDeviceDestroyIOProcID(p.device,outputID);
    if (inputID) AudioDeviceDestroyIOProcID(input,inputID);
    if (!failure && !self.cancelled) *result=AcousticMeasure(io.mic,atomic_load(&io.captured),rate,p.sampleRate);
    if (io.mic) { memset_s(io.mic,io.capacity*sizeof(float),0,io.capacity*sizeof(float)); free(io.mic); }
    free(io.reference);
    if (failure || self.cancelled) return probeIssue(error,failure?:@"校时已取消");
    if (result->status!=AcousticOK) return probeIssue(error,@"校准声不够清晰，已保留原设置");
    return YES;
}
@end
