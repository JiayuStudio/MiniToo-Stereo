#import "AutoSync.h"
#import "AcousticAlign.h"
#import "DirectVolume.h"
#import "PairClock.h"
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <unistd.h>

static NSString *const disabledKey=@"bt.disableAutomaticTiming";
static AudioDeviceID mediaDefault(void) {
    AudioObjectPropertyAddress a={kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,0};
    AudioDeviceID d=0; UInt32 n=sizeof(d);
    return AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&n,&d)?0:d;
}
static BOOL running(AudioDeviceID device) {
    AudioObjectPropertyAddress a={kAudioDevicePropertyDeviceIsRunningSomewhere,kAudioObjectPropertyScopeGlobal,0};
    UInt32 state=0,n=sizeof(state);
    return !AudioObjectGetPropertyData(device,&a,0,NULL,&n,&state) && state;
}
static BOOL audible(AudioDeviceID d) {
    BOOL mute=YES;
    NSNumber *gain=[DirectVolume levelForDevice:d muted:&mute];
    return gain && !mute && gain.floatValue>0;
}
// Lifecycle and UI state are confined to main. The only work that can touch a
// microphone runs serially, and cancellation is observed in each audio callback.
@implementation AutoSync {
    dispatch_queue_t _worker;
    PairClock *_clock;
    AudioDeviceID _device, _knownLeft, _knownRight;
    NSString *_left, *_right;
    AcousticProbe *_job;
    NSUInteger _generation;
    BOOL _needsMeasurement, _requesting, _suspended, _stopped, _retried, _waitingWithClock;
    BOOL _settingTime, _attemptedTime;
    Float64 _knownRate, _knownLFrames, _knownRFrames;
    NSTimeInterval _earliest, _lastPoll;
    AudioObjectPropertyListenerBlock _defaultListener;
}
@synthesize enabled=_enabled;
@synthesize status=_status;
- (BOOL)busy { return _job!=nil || _settingTime; }
- (instancetype)init {
    if ((self=[super init])) {
        _worker=dispatch_queue_create("studio.jiayu.minitoo.sync",DISPATCH_QUEUE_SERIAL);
        _clock=[PairClock new];
        _enabled=![NSUserDefaults.standardUserDefaults boolForKey:disabledKey];
        _status=_enabled?@"等待蓝牙双箱直连":@"自动校时已关闭";
        NSNotificationCenter *nc=NSWorkspace.sharedWorkspace.notificationCenter;
        [nc addObserver:self selector:@selector(sleeping:) name:NSWorkspaceWillSleepNotification object:nil];
        [nc addObserver:self selector:@selector(waking:) name:NSWorkspaceDidWakeNotification object:nil];
        __weak AutoSync *weak=self;
        _defaultListener=^(UInt32 count,const AudioObjectPropertyAddress *addresses) {
            AutoSync *sync=weak;
            if (sync && sync->_device && mediaDefault()!=sync->_device)
                [sync updateDevice:0 left:nil right:nil];
        };
        AudioObjectPropertyAddress a={kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,0};
        if (AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject,&a,dispatch_get_main_queue(),_defaultListener))
            _defaultListener=nil;
    }
    return self;
}
- (void)sleeping:(NSNotification *)note {
    _suspended=YES;
    [self updateDevice:0 left:nil right:nil];
}
- (void)waking:(NSNotification *)note {
    _suspended=NO;
    [self updateDevice:0 left:nil right:nil];
}
- (void)invalidate {
    ++_generation;
    [_job cancel]; _job=nil;
    _knownLeft=_knownRight=0;
    _knownRate=0;
    _retried=_waitingWithClock=NO;
    _settingTime=_attemptedTime=NO;
    _timeStatus=nil;
    _needsMeasurement=NO;
    PairClock *clock=_clock;
    dispatch_async(_worker,^{ [clock stop]; });
}
- (void)stop {
    if (_stopped) return;
    _stopped=YES;
    [self invalidate];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    if (_defaultListener) {
        AudioObjectPropertyAddress a={kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,0};
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject,&a,dispatch_get_main_queue(),_defaultListener);
        _defaultListener=nil;
    }
    // Let a pending write roll back and release the mic before normal quit.
    dispatch_sync(_worker,^{});
}
- (void)setEnabled:(BOOL)enabled {
    if (_enabled==enabled) return;
    _enabled=enabled;
    [NSUserDefaults.standardUserDefaults setBool:!enabled forKey:disabledKey];
    [self invalidate];
    _device=0;
    _status=enabled?@"等待蓝牙双箱直连":@"自动校时已关闭 · 保留当前补偿";
}
- (void)recalibrate {
    if (_stopped || _suspended || !_device || !_enabled || self.busy) return;
    _attemptedTime=NO;
    _retried=NO;
    _needsMeasurement=YES; _earliest=0;
    [self arm];
}
- (void)updateDevice:(AudioDeviceID)d left:(NSString *)l right:(NSString *)r {
    if (_stopped) return;
    if (!_enabled || _suspended || !l.length || !r.length || [l isEqual:r]) d=0;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (_device!=d || (d && (![_left isEqual:l] || ![_right isEqual:r]))) {
        [self invalidate];
        _device=d; _left=[l copy]; _right=[r copy];
        _needsMeasurement=d!=0;
        _earliest=now+.55;
        _lastPoll=now;
        _status=!_enabled?@"自动校时已关闭 · 保留当前补偿":
            (d?@"正在等待蓝牙稳定…":@"等待蓝牙双箱直连");
    }
    if (!_device || self.busy) return;
    if (!_needsMeasurement && now-_lastPoll>=2) {
        _lastPoll=now;
        PairLatency *p=[PairLatency currentLeftUID:l rightUID:r error:NULL];
        if (_knownLeft && (!p || _knownLeft!=p.leftDevice || _knownRight!=p.rightDevice ||
                           (_knownRate && (_knownRate!=p.sampleRate ||
                            _knownLFrames!=p.leftExtraFrames || _knownRFrames!=p.rightExtraFrames)) ||
                           !running(p.leftDevice) || !running(p.rightDevice))) {
            [self invalidate]; _needsMeasurement=YES; _earliest=now+1.;
            _status=@"音箱重新连接，准备校时…";
        }
    }
    if (_needsMeasurement && now>=_earliest) [self arm];
}
- (void)arm {
    if (self.deferMeasurement && self.deferMeasurement()) return;
    if (!_device || !_enabled || _suspended || _stopped || self.busy || !_needsMeasurement ||
        mediaDefault()!=_device) return;
    PairLatency *p=[PairLatency currentLeftUID:_left rightUID:_right error:NULL];
    if (!p || p.device!=_device) { _status=@"等待两只音箱就绪…"; return; }
    if (_timeWriter && !_attemptedTime) {
        _settingTime=_attemptedTime=YES;
        _status=@"正在向双箱发送北京时间…";
        NSUInteger token=++_generation;
        __weak AutoSync *weak=self;
        _timeWriter(_left,_right,^BOOL{
            AutoSync *s=weak;
            if (!s || token!=s->_generation || !s->_settingTime || mediaDefault()!=p.device) return NO;
            PairLatency *q=[PairLatency currentLeftUID:s->_left rightUID:s->_right error:NULL];
            return q.device==p.device && p.leftDevice==q.leftDevice && p.rightDevice==q.rightDevice;
        },^(BOOL sent,NSString *message){
            AutoSync *s=weak;
            if (!s || token!=s->_generation || !s->_settingTime) return;
            s->_settingTime=NO; s->_timeStatus=[message copy];
            // The RTC has whole-second precision. Transport success (or failure)
            // cannot indicate audio alignment, so always measure when permitted.
            if(mediaDefault()!=p.device) [s updateDevice:0 left:nil right:nil];
            else [s arm];
        });
        return;
    }
    if (!audible(_device)) { _status=@"静音中 · 恢复播放后校时"; return; }
    AVAuthorizationStatus permission=[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (permission!=AVAuthorizationStatusAuthorized) {
        BOOL pending=permission==AVAuthorizationStatusNotDetermined;
        double delay=(p.leftExtraFrames-p.rightExtraFrames)*1000./p.sampleRate;
        NSString *current=fabs(delay)<.01 ? @"仍可播放" : [NSString stringWithFormat:@"%@补偿 %.2f ms",
             delay>0?@"左箱":@"右箱",fabs(delay)];
        _status=[NSString stringWithFormat:@"%@ · %@",pending?@"等待麦克风授权":@"麦克风未授权",current];
        // A pending system dialog must not tear down an already calibrated pair.
        // Only output silence, never start an input before the grant.
        if(pending && !_waitingWithClock && fabs(delay)>=.01) {
            _waitingWithClock=YES;
            PairClock *clock=_clock;
            dispatch_async(_worker,^{ [clock hold:p.device]; });
        } else if(!pending && _waitingWithClock) {
            _waitingWithClock=NO;
            PairClock *clock=_clock;
            dispatch_async(_worker,^{ [clock stop]; });
        }
        if (!_requesting && permission==AVAuthorizationStatusNotDetermined) {
            _requesting=YES;
            __weak AutoSync *weak=self;
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL allow) {
                dispatch_async(dispatch_get_main_queue(),^{
                    AutoSync *s=weak;
                    if (!s || s->_stopped) return;
                    s->_requesting=NO;
                    if (allow) [s arm];
                    else if (s->_device) s->_status=@"麦克风未授权 · 保留当前补偿";
                });
            }];
        }
        return;
    }
    _needsMeasurement=NO;
    _status=@"正在稳定蓝牙时钟…";
    NSUInteger token=++_generation;
    AcousticProbe *job=[AcousticProbe new]; _job=job;
    PairClock *clock=_clock;
    __weak AutoSync *weak=self;
    dispatch_async(_worker,^{
        @autoreleasepool {
            BOOL warm=running(p.leftDevice) && running(p.rightDevice);
            BOOL held=!job.cancelled && [clock hold:p.device];
            for(int i=0;held && !job.cancelled && i<(warm?18:160);i++) usleep(50000);
            AcousticAlign *alignment=[AcousticAlign new];
            if(held && !job.cancelled && mediaDefault()==p.device) {
                [alignment run:p probe:job report:^(NSString *s){
                    dispatch_async(dispatch_get_main_queue(),^{
                        AutoSync *t=weak;
                        if(t && token==t->_generation) t->_status=[s copy];
                    });
                }];
            }
            dispatch_async(dispatch_get_main_queue(),^{
                AutoSync *t=weak;
                if(!t || token!=t->_generation || job.cancelled) return;
                t->_job=nil;
                if (mediaDefault()!=p.device) { [t updateDevice:0 left:nil right:nil]; return; }
                t->_status=alignment.message?:@"无法保持蓝牙时钟";
                if(held) {
                    t->_knownLeft=p.leftDevice; t->_knownRight=p.rightDevice;
                    t->_knownRate=alignment.finalRoute.sampleRate;
                    t->_knownLFrames=alignment.finalRoute.leftExtraFrames;
                    t->_knownRFrames=alignment.finalRoute.rightExtraFrames;
                }
                if(!audible(p.device)) {
                    t->_needsMeasurement=YES;
                    t->_status=@"静音中 · 恢复播放后校时";
                } else if (!alignment.verified && !t->_retried && (!held || alignment.finalRoute)) {
                    // One delayed retry per connection. Never play a probe train on a timer forever.
                    t->_retried=YES;
                    t->_needsMeasurement=YES;
                    t->_earliest=NSProcessInfo.processInfo.systemUptime+12;
                    t->_status=@"校时未稳定 · 稍后自动重试一次";
                }
            });
        }
    });
}
@end
