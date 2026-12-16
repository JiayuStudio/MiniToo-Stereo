#import "MiniSpectrum.h"
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <Accelerate/Accelerate.h>
#import <os/lock.h>
#import <math.h>

enum { N = 2048, Blocks = 8, Samples = N * Blocks, Bands = 16 };
typedef struct {
    os_unfair_lock lock;
    UInt32 slot[2], head, used;
    float samples[2][Samples];
} SpectrumRing;

static NSData *property(AudioObjectID id, UInt32 selector, UInt32 scope) {
    AudioObjectPropertyAddress address = {selector, scope, 0};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(id,&address,0,NULL,&size) || !size) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(id,&address,0,NULL,&size,data.mutableBytes)) return nil;
    data.length = size;
    return data;
}
static NSString *deviceUID(AudioDeviceID device) {
    AudioObjectPropertyAddress a = {kAudioDevicePropertyDeviceUID,kAudioObjectPropertyScopeGlobal,0};
    CFStringRef uid = NULL;
    UInt32 size = sizeof(uid);
    if (AudioObjectGetPropertyData(device,&a,0,NULL,&size,&uid)) return nil;
    return CFBridgingRelease(uid);
}

// The callback only copies PCM. Transform work, UI and Bluetooth writes run outside HAL.
static OSStatus sampleInput(AudioDeviceID device,const AudioTimeStamp *now,const AudioBufferList *input,
    const AudioTimeStamp *it,AudioBufferList *out,const AudioTimeStamp *ot,void *ctx) {
    SpectrumRing *ring = ctx;
    if (!input) return noErr;
    const AudioBuffer *buffers[2] = {NULL,NULL};
    UInt32 offsets[2] = {0,0}, first = 0;
    for (UInt32 i=0;i<input->mNumberBuffers;i++) {
        const AudioBuffer *b = &input->mBuffers[i];
        for (int side=0;side<2;side++) {
            if (ring->slot[side] >= first && ring->slot[side] < first+b->mNumberChannels) {
                buffers[side]=b;
                offsets[side]=ring->slot[side]-first;
            }
        }
        first += b->mNumberChannels;
    }
    if (!buffers[0] || !buffers[1] || !buffers[0]->mData || !buffers[1]->mData) return noErr;
    UInt32 frames = MIN(buffers[0]->mDataByteSize/(buffers[0]->mNumberChannels*sizeof(float)),
                        buffers[1]->mDataByteSize/(buffers[1]->mNumberChannels*sizeof(float)));
    if (!frames || !os_unfair_lock_trylock(&ring->lock)) return noErr;
    for (int side=0;side<2;side++) {
        const float *v=(const float *)buffers[side]->mData+offsets[side];
        for (UInt32 f=0;f<frames;f++)
            ring->samples[side][(ring->head+f)%Samples]=v[f*buffers[side]->mNumberChannels];
    }
    ring->head=(ring->head+frames)%Samples;
    ring->used=MIN((UInt32)Samples,ring->used+frames);
    os_unfair_lock_unlock(&ring->lock);
    return noErr;
}

static void analyze(const float *samples, UInt32 count, Float64 rate, FFTSetup setup, const float *window, float *power) {
    float real[N], imag[N];
    int bucket[N/2];
    double upper=fmin(18000,rate/2), lower=40;
    for(int k=0;k<N/2;k++){
        double hz=k*rate/N;
        bucket[k]=(hz>=lower && hz<upper)?(int)(Bands*log(hz/lower)/log(upper/lower)):-1;
    }
    for(UInt32 start=0;start+N<=count;start+=N/2) {
        vDSP_vmul(samples+start,1,window,1,real,1,N);
        memset(imag,0,sizeof(imag));
        DSPSplitComplex fft={real,imag};
        vDSP_fft_zip(setup,&fft,1,11,FFT_FORWARD);
        for(int k=1;k<N/2;k++) {
            int b=bucket[k];
            if(b<0 || b>=Bands) continue;
            power[b]=fmaxf(power[b],real[k]*real[k]+imag[k]*imag[k]);
        }
    }
}

// Independent of RFCOMM latency. Keep only one half-window of overlap plus any
// incomplete hop in the ring, and the highest power per band since the last read.
typedef struct {
    SpectrumRing ring;
    float copy[2][Samples], window[N], peak[2][Bands];
    FFTSetup fft;
    Float64 rate;
    BOOL ready;
} SpectrumAnalyzer;

static SpectrumAnalyzer *newAnalyzer(void) {
    SpectrumAnalyzer *a=calloc(1,sizeof(*a));
    if (!a) return NULL;
    a->fft=vDSP_create_fftsetup(11,kFFTRadix2);
    if (!a->fft) { free(a); return NULL; }
    for (int i=0;i<N;i++) a->window[i]=.5f-.5f*cosf(2*M_PI*i/N);
    return a;
}
static void freeAnalyzer(SpectrumAnalyzer *a) {
    if (!a) return;
    vDSP_destroy_fftsetup(a->fft);
    free(a);
}
static void collectPeaks(SpectrumAnalyzer *a) {
    SpectrumRing *ring=&a->ring;
    os_unfair_lock_lock(&ring->lock);
    UInt32 used=ring->used;
    if (used<N) { os_unfair_lock_unlock(&ring->lock); return; }
    UInt32 first=(ring->head+Samples-used)%Samples;
    UInt32 complete=used-used%(N/2), take=MIN(complete,Samples-first);
    for (int side=0;side<2;side++) {
        memcpy(a->copy[side],ring->samples[side]+first,take*sizeof(float));
        memcpy(a->copy[side]+take,ring->samples[side],(complete-take)*sizeof(float));
    }
    ring->used-=complete-N/2;
    os_unfair_lock_unlock(&ring->lock);
    for (int side=0;side<2;side++)
        analyze(a->copy[side],complete,a->rate,a->fft,a->window,a->peak[side]);
    a->ready=YES;
}
static NSArray<NSNumber *> *normalized(const float *power) {
    NSMutableArray *bands=[NSMutableArray arrayWithCapacity:Bands];
    for(int i=0;i<Bands;i++) {
        // A full-scale sine has an FFT magnitude of N/4 after the Hann window.
        float db=10*log10f(fmaxf(power[i],1e-16f))-20*log10f(N*.25f);
        [bands addObject:@(fminf(1,fmaxf(0,(db+66.f)/60.f)))];
    }
    return bands;
}
static NSArray<NSArray<NSNumber *> *> *takePeaks(SpectrumAnalyzer *a) {
    collectPeaks(a);
    if (!a->ready) return nil;
    NSArray *levels=@[normalized(a->peak[0]),normalized(a->peak[1])];
    memset(a->peak,0,sizeof(a->peak));
    return levels;
}

@implementation MiniSpectrum {
    AudioObjectID _taps[2];
    NSUInteger _ntaps;
    AudioDeviceID _aggregate;
    AudioDeviceIOProcID _io;
    BOOL _started;
    SpectrumAnalyzer *_analyzer;
    dispatch_queue_t _analysisQueue;
    dispatch_source_t _analysisTimer;
}
- (BOOL)fail:(NSError **)error message:(NSString *)message status:(OSStatus)status {
    [self stop];
    if (error) *error=[NSError errorWithDomain:@"MiniToo.Spectrum" code:status userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
- (BOOL)startDevice:(AudioDeviceID)device error:(NSError **)error {
    [self stop];
    if (@available(macOS 14.2,*)) {
        UInt32 output=kAudioObjectPropertyScopeOutput, global=kAudioObjectPropertyScopeGlobal;
        NSString *uid=deviceUID(device);
        NSData *streams=property(device,kAudioDevicePropertyStreams,output);
        NSData *stereo=property(device,kAudioDevicePropertyPreferredChannelsForStereo,output);
        if (!uid || !streams.length || stereo.length!=2*sizeof(UInt32))
            return [self fail:error message:@"请选择已连接的双箱聚合输出。" status:-1];
        _analyzer=newAnalyzer();
        if(!_analyzer) return [self fail:error message:@"无法分配频谱缓冲区。" status:-1];
        SpectrumAnalyzer *analyzer=_analyzer;
        SpectrumRing *ring=&analyzer->ring;
        const UInt32 *desired=stereo.bytes;
        const AudioStreamID *ids=streams.bytes;
        UInt32 firstTapLane=0;
        BOOL found[2]={NO,NO};
        NSMutableArray *tapList=[NSMutableArray array];
        for(NSUInteger i=0;i<streams.length/sizeof(*ids);i++) {
            NSData *f=property(ids[i],kAudioStreamPropertyVirtualFormat,global);
            NSData *sc=property(ids[i],kAudioStreamPropertyStartingChannel,global);
            if(f.length!=sizeof(AudioStreamBasicDescription) || sc.length!=sizeof(UInt32)) continue;
            AudioStreamBasicDescription fmt=*(const AudioStreamBasicDescription *)f.bytes;
            UInt32 first=*(const UInt32 *)sc.bytes, n=fmt.mChannelsPerFrame;
            BOOL needed=NO;
            for(int side=0;side<2;side++) if(desired[side]>=first && desired[side]<first+n) {
                found[side]=YES; needed=YES; ring->slot[side]=firstTapLane+desired[side]-first;
            }
            if (!needed) continue;
            if (_ntaps>=2) return [self fail:error message:@"设备的声道布局不受支持。" status:-1];
            CATapDescription *desc=[[CATapDescription alloc] initExcludingProcesses:@[] andDeviceUID:uid withStream:(NSInteger)i];
            desc.name=@"MiniToo 音乐频谱"; desc.privateTap=YES; desc.muteBehavior=CATapUnmuted;
            AudioObjectID tap=0; OSStatus s=AudioHardwareCreateProcessTap(desc,&tap);
            if(s || !tap) return [self fail:error message:@"无法读取系统播放音频。请在「隐私与安全性」中允许本 App 录制系统音频。" status:s];
            _taps[_ntaps++]=tap;
            NSData *format=property(tap,kAudioTapPropertyFormat,global);
            AudioStreamBasicDescription actual={0};
            if(format.length==sizeof(actual)) [format getBytes:&actual length:sizeof(actual)];
            if(actual.mFormatID!=kAudioFormatLinearPCM || !(actual.mFormatFlags & kAudioFormatFlagIsFloat) ||
               actual.mBitsPerChannel!=32 || actual.mChannelsPerFrame!=n || !isfinite(actual.mSampleRate) || actual.mSampleRate<8000 ||
               (analyzer->rate>0 && fabs(analyzer->rate-actual.mSampleRate)>1))
                return [self fail:error message:@"聚合输出的采样格式已变化，请重新选择双箱输出。" status:-1];
            analyzer->rate=actual.mSampleRate;
            firstTapLane+=n;
            [tapList addObject:@{@kAudioSubTapUIDKey:desc.UUID.UUIDString,@kAudioSubTapDriftCompensationKey:@YES}];
        }
        if(!found[0] || !found[1]) return [self fail:error message:@"双箱声道已变化，请重新创建聚合。" status:-1];
        NSDictionary *capture=@{@kAudioAggregateDeviceUIDKey:NSUUID.UUID.UUIDString,
            @kAudioAggregateDeviceNameKey:@"MiniToo 实时频谱采集", @kAudioAggregateDeviceIsPrivateKey:@YES,
            @kAudioAggregateDeviceTapAutoStartKey:@YES, @kAudioAggregateDeviceTapListKey:tapList};
        OSStatus s=AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)capture,&_aggregate);
        if (!s) s=AudioDeviceCreateIOProcID(_aggregate,sampleInput,ring,&_io);
        if (!s) s=AudioDeviceStart(_aggregate,_io);
        if (s) return [self fail:error message:@"无法启动频谱采集，请检查系统音频录制权限。" status:s];
        _started=YES;
        _analysisQueue=dispatch_queue_create("studio.jiayu.minitoo.spectrum",DISPATCH_QUEUE_SERIAL);
        _analysisTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,_analysisQueue);
        uint64_t interval=(uint64_t)(NSEC_PER_SEC*fmin(.060,Samples/(4.0*analyzer->rate)));
        dispatch_source_set_timer(_analysisTimer,dispatch_time(DISPATCH_TIME_NOW,interval),interval,interval/10);
        dispatch_source_set_event_handler(_analysisTimer,^{ collectPeaks(analyzer); });
        // stop() first detaches the IOProc. The cancel handler runs after any active FFT.
        dispatch_source_set_cancel_handler(_analysisTimer,^{ freeAnalyzer(analyzer); });
        dispatch_resume(_analysisTimer);
        return YES;
    }
    return [self fail:error message:@"小屏实时频谱需要 macOS 14.2 或更新版本。" status:-1];
}
- (NSArray<NSArray<NSNumber *> *> *)levels {
    if (!_started || !_analyzer) return nil;
    SpectrumAnalyzer *analyzer=_analyzer;
    __block NSArray *levels=nil;
    dispatch_sync(_analysisQueue,^{ levels=takePeaks(analyzer); });
    return levels;
}
- (void)stop {
    if(_started) AudioDeviceStop(_aggregate,_io);
    if(_io) AudioDeviceDestroyIOProcID(_aggregate,_io);
    if(_aggregate) AudioHardwareDestroyAggregateDevice(_aggregate);
    if(@available(macOS 14.2,*)) for(NSUInteger i=0;i<_ntaps;i++) AudioHardwareDestroyProcessTap(_taps[i]);
    _ntaps=0; _io=NULL; _aggregate=0; _started=NO;
    if (_analysisTimer) dispatch_source_cancel(_analysisTimer);
    else freeAnalyzer(_analyzer);
    _analysisTimer=nil; _analysisQueue=nil; _analyzer=NULL;
}
- (void)dealloc { [self stop]; }
@end
