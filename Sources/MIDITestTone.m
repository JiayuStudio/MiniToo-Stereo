#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <math.h>
#import "PairEngine.h"

static AVAudioPlayer *activeTone;
static NSTimer *toneMonitor;

void StopMIDIPairTest(void) {
    [toneMonitor invalidate];
    toneMonitor = nil;
    [activeTone stop];
    activeTone = nil;
}

static void append16(NSMutableData *data, uint16_t value) {
    uint16_t le = CFSwapInt16HostToLittle(value);
    [data appendBytes:&le length:2];
}
static void append32(NSMutableData *data, uint32_t value) {
    uint32_t le = CFSwapInt32HostToLittle(value);
    [data appendBytes:&le length:4];
}

// An ordinary stereo WAV follows the aggregate's speaker configuration,
// using the same playback API as an application opening a local music file.
static NSData *stereoPulses(NSInteger mode) {
    const uint32_t rate = 44100;
    const uint32_t frames = rate * 17 / 10;
    const uint32_t length = frames * 4;
    NSMutableData *wave = [NSMutableData dataWithCapacity:44 + length];
    [wave appendBytes:"RIFF" length:4];
    append32(wave, 36 + length);
    [wave appendBytes:"WAVEfmt " length:8];
    append32(wave, 16);
    append16(wave, 1);
    append16(wave, 2);
    append32(wave, rate);
    append32(wave, rate * 4);
    append16(wave, 4);
    append16(wave, 16);
    [wave appendBytes:"data" length:4];
    append32(wave, length);
    // Preroll allows idle Bluetooth endpoints time to open their A2DP streams.
    NSUInteger offset = wave.length;
    [wave increaseLengthBy:length];
    int16_t *samples = (int16_t *)((uint8_t *)wave.mutableBytes + offset);
    for (uint32_t i = rate / 4; i < frames; ++i) {
        uint32_t sample = i - rate / 4;
        if (sample >= 3*(rate/2)) break;
        double t = (sample % (rate/2)) / (double)rate;
        if (t >= 0.10) continue;
        double envelope = fmin(1, fmin(t / .005, (.10 - t) / .012));
        int16_t tick = (int16_t)lrint(2000 * envelope * sin(2 * M_PI * 660 * t));
        samples[2*i] = (mode & 1) ? tick : 0;
        samples[2*i+1] = (mode & 2) ? tick : 0;
    }
    return wave;
}

BOOL PlayMIDIPairTest(AudioDeviceID device, NSInteger mode, NSError **error) {
    StopMIDIPairTest();
    NSString *issue = [PairEngine directTestIssueForDevice:device mode:mode];
    if (issue) {
        if (error) *error = [NSError errorWithDomain:@"MiniToo.MIDITest" code:2
                                             userInfo:@{NSLocalizedDescriptionKey:issue}];
        return NO;
    }
    AudioObjectPropertyAddress address = {kAudioDevicePropertyDeviceUID,kAudioObjectPropertyScopeGlobal,0};
    CFStringRef value = NULL;
    UInt32 size = sizeof(value);
    OSStatus status = AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &value);
    NSString *uid = CFBridgingRelease(value);
    if (!status && uid.length && mode >= 1 && mode <= 3) {
        activeTone = [[AVAudioPlayer alloc] initWithData:stereoPulses(mode) fileTypeHint:AVFileTypeWAVE error:error];
        activeTone.currentDevice = uid;
        if ([activeTone.currentDevice isEqual:uid] && [activeTone prepareToPlay] &&
            ![PairEngine directTestIssueForDevice:device mode:mode] && [activeTone play]) {
            // Stop the sequence on a muted, zero-volume or detached endpoint.
            // Common modes keep the guard alive during the USB confirmation sheet.
            toneMonitor = [NSTimer timerWithTimeInterval:.02 repeats:YES block:^(NSTimer *timer) {
                if (toneMonitor != timer) return;
                if (!activeTone.playing || ![activeTone.currentDevice isEqual:uid] ||
                    [PairEngine directTestIssueForDevice:device mode:mode]) StopMIDIPairTest();
            }];
            [NSRunLoop.mainRunLoop addTimer:toneMonitor forMode:NSRunLoopCommonModes];
            return YES;
        }
    }
    StopMIDIPairTest();
    if (error && !*error) *error = [NSError errorWithDomain:@"MiniToo.MIDITest" code:1 userInfo:
                                    @{NSLocalizedDescriptionKey:@"聚合设备未能播放试听音，请检查音箱连接。"}];
    return NO;
}
