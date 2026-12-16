#import "AcousticAlign.h"
#import <math.h>
#import <unistd.h>

static const double targetMS=1.0;
static BOOL usable(AcousticEstimate a) {
    return a.status==AcousticOK && a.pairs==3 && a.confidence>=.32 && a.confidence<=1 &&
           isfinite(a.delayMS) && fabs(a.delayMS)<=150 && a.spreadMS>=0 && a.spreadMS<=1;
}
BOOL CorrectionFrames(PairLatency *p, AcousticEstimate a, double *left, double *right) {
    if (!p || !usable(a) || !(p.sampleRate>=32000 && p.sampleRate<=96000) ||
        !isfinite(p.leftExtraFrames) || !isfinite(p.rightExtraFrames)) return NO;
    double frames=round(p.leftExtraFrames-p.rightExtraFrames + a.delayMS*p.sampleRate/1000.);
    if (fabs(frames)>.15*p.sampleRate) return NO;
    // Keep a pre-existing common delay intact and avoid accumulating delay on both sides.
    double base=fmin(p.leftExtraFrames,p.rightExtraFrames);
    *left=base+fmax(0,frames); *right=base+fmax(0,-frames);
    return YES;
}
static BOOL sameRoute(PairLatency *p) {
    PairLatency *fresh=[PairLatency currentLeftUID:p.leftUID rightUID:p.rightUID error:NULL];
    return fresh && fresh.device==p.device && fresh.leftDevice==p.leftDevice && fresh.rightDevice==p.rightDevice &&
           fresh.sampleRate==p.sampleRate && fresh.leftExtraFrames==p.leftExtraFrames &&
           fresh.rightExtraFrames==p.rightExtraFrames;
}
static BOOL waitForClock(PairLatency *p, AcousticProbe *probe, int intervals) {
    for(int i=0;i<intervals;i++) {
        if(probe.cancelled) return NO;
        usleep(50000);
    }
    return !probe.cancelled && sameRoute(p);
}
static NSString *summary(PairLatency *p, double residual) {
    double ms=(p.leftExtraFrames-p.rightExtraFrames)*1000./p.sampleRate;
    NSString *side=fabs(ms)<.01 ? @"无额外延迟" :
        [NSString stringWithFormat:@"%@补偿 %.2f ms",ms>0?@"左箱":@"右箱",fabs(ms)];
    return [NSString stringWithFormat:@"%@ · 实测差 %.2f ms",side,fabs(residual)];
}
@implementation AcousticAlign
- (void)run:(PairLatency *)initial probe:(AcousticProbe *)probe report:(void (^)(NSString *))report {
    _verified=NO;
    _residual=NAN;
    _finalRoute=nil;
    PairLatency *current=initial, *best=initial;
    double bestError=INFINITY;
    NSString *reason=@"校时未完成";
    float peak=.032f;
    int changes=0;
    BOOL provisional=NO;
    for (int pass=0;pass<4;pass++) {
        @autoreleasepool {
            if(probe.cancelled || !sameRoute(current)) { reason=@"输出已变化"; break; }
            report(provisional ? @"正在复测补偿效果…" : @"正在测量左右到达时间…");
            if (probe.cancelled || !sameRoute(current)) { reason=@"输出已变化"; break; }
            AcousticEstimate a={0};
            NSError *error=nil;
            BOOL ok=[probe measure:current peak:peak result:&a error:&error];
            if (!ok || !usable(a)) {
                reason=error.localizedDescription?:@"校准声不稳定";
                if (a.status==AcousticInvalid || a.status==AcousticOutOfRange || pass>=3 ||
                    !waitForClock(current,probe,16)) break;
                if (a.status==AcousticWeak) peak=fminf(.063f,peak*1.4f);
                continue;
            }
            if (probe.cancelled || !sameRoute(current)) { reason=@"输出已变化"; break; }
            report([NSString stringWithFormat:@"%@（%@）",summary(current,a.delayMS),
                    a.delayMS>0?@"右晚":(a.delayMS<0?@"左晚":@"同时")]);
            if (probe.cancelled || !sameRoute(current)) { reason=@"输出已变化"; break; }
            if (fabs(a.delayMS)<fabs(bestError)) {
                bestError=a.delayMS;
                best=current;
                provisional=NO;
            }
            if (fabs(a.delayMS)<=targetMS) {
                _verified=YES; _finalRoute=current; _residual=a.delayMS;
                _message=[@"已校时 · " stringByAppendingString:summary(current,a.delayMS)];
                return;
            }
            reason=@"延迟仍有波动";
            if (changes>=2 || pass>=3 || (provisional && fabs(a.delayMS)>fabs(bestError)+2.)) break;
            double l=0,r=0;
            if(!CorrectionFrames(current,a,&l,&r) || probe.cancelled) break;
            PairLatency *next=[current applyLeftFrames:@(l) rightFrames:@(r) error:&error];
            if (!next) { reason=error.localizedDescription?:@"延迟写入失败"; break; }
            current=next;
            provisional=YES;
            changes++;
            // The subdevice value reads back before both wireless buffers settle.
            if(!waitForClock(current,probe,30)) { reason=@"输出已变化"; break; }
        }
    }
    // Never publish an unmeasured candidate as a success. Roll back only if we
    // still own the exact hardware, default route and the values we just wrote.
    if (provisional) {
        PairLatency *restored=[current applyLeftFrames:@(best.leftExtraFrames)
                                          rightFrames:@(best.rightExtraFrames) error:NULL];
        if (!restored) { _message=@"输出已变化，等待重新测量"; return; }
        current=restored;
    }
    if (sameRoute(current)) {
        _finalRoute=current;
        _residual=bestError;
    }
    _message=isfinite(_residual) ? [NSString stringWithFormat:@"仍有波动 · 最小实测差 %.2f ms",fabs(_residual)] :
                                   reason;
}
@end
