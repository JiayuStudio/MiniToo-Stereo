// MiniToo raw 0x18. Wall time is independent of the A2DP sample clocks.
// This command has no documented RTC readback. Report transport only.
static NSData *beijingPacket(NSDate *date) {
    NSCalendar *calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone=[NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
    NSDateComponents *c=[calendar components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|
        NSCalendarUnitHour|NSCalendarUnitMinute|NSCalendarUnitSecond|NSCalendarUnitWeekday fromDate:date];
    if (c.year<2000 || c.year>2099) return nil;
    uint8_t p[15]={1,11,0,0x18,c.year%100,c.year/100,c.month,c.day,c.hour,c.minute,c.second,c.weekday-1,0,0,2};
    uint16_t checksum=0;
    for (int i=1;i<=11;i++) checksum+=p[i];
    p[12]=checksum; p[13]=checksum>>8;
    return [NSData dataWithBytes:p length:sizeof(p)];
}

@interface MiniTimeJob : NSObject <IOBluetoothRFCOMMChannelDelegate>
@property (copy) BOOL (^current)(void);
@property (copy) void (^done)(BOOL,NSString *);
- (void)beginLeft:(IOBluetoothDevice *)l right:(IOBluetoothDevice *)r;
@end
@implementation MiniTimeJob {
    IOBluetoothDevice *_devices[2];
    IOBluetoothRFCOMMChannel *_ports[2];
    NSData *_packet;
    NSUInteger _opened, _written, _rescheduled;
    dispatch_source_t _boundary;
    id _timingActivity;
    NSString *_stamp;
    double _dispatchMS[2], _latenessMS;
}
- (void)clearTimer {
    if(_boundary) { dispatch_source_cancel(_boundary); _boundary=nil; }
    if(_timingActivity) {
        [NSProcessInfo.processInfo endActivity:_timingActivity];
        _timingActivity=nil;
    }
}
- (void)finish:(NSString *)failure {
    if (!_done) return;
    [self clearTimer];
    void (^callback)(BOOL,NSString *)=_done;
    _done=nil;
    for(int i=0;i<2;i++) {
        [_ports[i] setDelegate:nil];
        [_ports[i] closeChannel];
        _ports[i]=nil;
    }
    NSString *result=failure ?: [NSString stringWithFormat:@"已向两箱发送北京时间 %@ · 整秒偏差 %+.2f ms · 提交相差 %.3f ms（无机身回读）",
                                 _stamp,_latenessMS,fabs(_dispatchMS[1]-_dispatchMS[0])];
    callback(!failure,result);
}
- (void)beginLeft:(IOBluetoothDevice *)l right:(IOBluetoothDevice *)r {
    if (!l.isConnected || !r.isConnected || l==r || !_current()) { [self finish:@"蓝牙双箱未就绪"]; return; }
    for(int i=0;i<2;i++) {
        IOBluetoothDevice *d=i?r:l;
        BOOL found=NO;
        for (IOBluetoothSDPServiceRecord *s in d.services) {
            BluetoothRFCOMMChannelID ch=0;
            if ([s.getServiceName isEqual:@"JL_SPP"] && ![s getRFCOMMChannelID:&ch] && ch==1) found=YES;
        }
        if(!found) { [self finish:@"机身时间服务不可用"]; return; }
    }
    _devices[0]=l; _devices[1]=r;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,9*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(self->_done) [self finish:[NSString stringWithFormat:@"机身时间发送超时（通道 %lu，送出 %lu）",
                         (unsigned long)self->_opened,(unsigned long)self->_written]];
    });
    // Discovery creates IOBluetooth's coordinator synchronously but its initial
    // powered-on notification arrives on the next run-loop turns.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        [self openPort:0];
    });
}
- (void)openPort:(int)i {
    if(!_done || !_current()) { [self finish:@"已切换输出"]; return; }
    IOBluetoothRFCOMMChannel *port=nil;
    IOReturn result=[_devices[i] openRFCOMMChannelAsync:&port withChannelID:1 delegate:self];
    _ports[i]=port;
    if(result || !port) [self finish:@"机身时间通道忙"];
}
- (void)schedule {
    if (!_done) return;
    if (!_current()) { [self finish:@"已切换输出"]; return; }
    double target=ceil(NSDate.date.timeIntervalSince1970+.42);
    NSDate *when=[NSDate dateWithTimeIntervalSince1970:target];
    _packet=beijingPacket(when);
    if (!_packet) { [self finish:@"北京时间无效"]; return; }
    NSDateFormatter *fmt=[NSDateFormatter new];
    fmt.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    fmt.timeZone=[NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
    fmt.dateFormat=@"yyyy-MM-dd HH:mm:ss";
    _stamp=[fmt stringFromDate:when];
    struct timespec deadline={(time_t)target,0};
    // Ordinary dispatch_after can coalesce this event with the background
    // application's 1 s UI refresh. Use a single strict wall-clock deadline.
    [self clearTimer];
    _timingActivity=[NSProcessInfo.processInfo beginActivityWithOptions:
                     NSActivityUserInitiatedAllowingIdleSystemSleep|NSActivityLatencyCritical
                     reason:@"等待两只 MiniToo 的同一北京时间整秒"];
    _boundary=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,DISPATCH_TIMER_STRICT,dispatch_get_main_queue());
    dispatch_source_set_timer(_boundary,dispatch_walltime(&deadline,0),DISPATCH_TIME_FOREVER,0);
    __weak MiniTimeJob *weakJob=self;
    dispatch_source_set_event_handler(_boundary,^{
        MiniTimeJob *self=weakJob;
        if(!self) return;
        if(!self->_done) return;
        if(!self->_current()) { [self finish:@"已切换输出"]; return; }
        self->_latenessMS=(NSDate.date.timeIntervalSince1970-target)*1000.;
        if(fabs(self->_latenessMS)>30.) {
            if (++self->_rescheduled<=2) [self schedule];
            else [self finish:@"等待整秒超时"];
            return;
        }
        IOReturn result[2]={0};
        for(int i=0;i<2;i++) {
            self->_dispatchMS[i]=NSProcessInfo.processInfo.systemUptime*1000.;
            result[i]=[self->_ports[i] writeAsync:(void *)self->_packet.bytes
                         length:(UInt16)self->_packet.length refcon:(void *)(uintptr_t)(i+1)];
        }
        [self clearTimer];
        if (result[0] || result[1]) [self finish:@"机身时间未能全部发送"];
    });
    dispatch_resume(_boundary);
}
- (void)rfcommChannelOpenComplete:(IOBluetoothRFCOMMChannel *)port status:(IOReturn)status {
    dispatch_async(dispatch_get_main_queue(),^{
        if (!self->_done || self->_opened==3) return;
        if(status) { [self finish:@"机身时间通道未就绪"]; return; }
        if (self->_ports[0]==port) self->_opened|=1;
        if (self->_ports[1]==port) self->_opened|=2;
        if (self->_opened==1 && !self->_ports[1]) [self openPort:1];
        else if (self->_opened==3) [self schedule];
    });
}
- (void)rfcommChannelWriteComplete:(IOBluetoothRFCOMMChannel *)port refcon:(void *)ref status:(IOReturn)status {
    dispatch_async(dispatch_get_main_queue(),^{
        if (!self->_done || self->_written==3) return;
        if(status) { [self finish:@"机身时间传输失败"]; return; }
        for(int i=0;i<2;i++) if(self->_ports[i]==port && (uintptr_t)ref==i+1u) self->_written|=1u<<i;
        if(self->_written==3) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,150*NSEC_PER_MSEC),
                                             dispatch_get_main_queue(),^{ [self finish:nil]; });
    });
}
- (void)rfcommChannelWriteComplete:(IOBluetoothRFCOMMChannel *)port refcon:(void *)ref status:(IOReturn)status bytesWritten:(size_t)length {
    [self rfcommChannelWriteComplete:port refcon:ref status:length==15 ? status : kIOReturnUnderrun];
}
- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)port {
    dispatch_async(dispatch_get_main_queue(),^{
        if (self->_written!=3 && (self->_ports[0]==port || self->_ports[1]==port)) [self finish:@"机身时间连接中断"];
    });
}
@end
