#import "ScreenLabels.h"
#import <IOBluetooth/IOBluetooth.h>
#import "ScreenArtwork.inc"
#import <zstd.h>
#import <math.h>

static NSString *canonical(NSString *address) {
    NSString *s = [address.uppercaseString stringByReplacingOccurrencesOfString:@"-" withString:@":"];
    NSRegularExpression *format = [NSRegularExpression regularExpressionWithPattern:@"^([0-9A-F]{2}:){5}[0-9A-F]{2}$" options:0 error:NULL];
    return s.length == 17 && [format numberOfMatchesInString:s options:0 range:NSMakeRange(0,s.length)] ? s : nil;
}
static BOOL isMiniTooName(NSString *name) {
    return [[name.lowercaseString stringByReplacingOccurrencesOfString:@" " withString:@""] containsString:@"minitoo"];
}
static IOBluetoothDevice *pairedMini(NSString *address) {
    for (IOBluetoothDevice *device in [IOBluetoothDevice pairedDevices]) {
        if (isMiniTooName(device.name) && [canonical(device.addressString) isEqual:address]) return device;
    }
    return nil;
}
static NSData *messageFrame(NSData *body) {
    NSMutableData *packet = [NSMutableData dataWithLength:body.length + 7];
    uint8_t *p = packet.mutableBytes;
    NSUInteger len = packet.length - 4;
    p[0] = 1; p[1] = len; p[2] = len >> 8; p[3] = 0x8b;
    [body getBytes:p + 4 length:body.length];
    uint16_t sum = 0;
    for (NSUInteger n=1; n<packet.length-3; n++) sum += p[n];
    p[packet.length-3] = sum; p[packet.length-2] = sum >> 8; p[packet.length-1] = 2;
    return packet;
}


// A 160 × 128 frame contains a permanent channel glyph and sixteen measured bands.
// Only fill rectangles change between snapshots. Repeated meter levels compress well.
typedef struct { uint8_t r,g,b; } RGB;
enum { ScreenW = 160, ScreenH = 128, BandCount = 16, MeterSteps = 16 };
static void fillRect(RGB *image, int x, int y, int width, int height, RGB color) {
    for (int row = y; row < y + height; row++)
        for (int col = x; col < x + width; col++) image[row * ScreenW + col] = color;
}
static NSData *spectrumPayload(NSArray<NSNumber *> *bands, BOOL left) {
    if (bands.count != BandCount) return nil;
    uint8_t bars[BandCount];
    for (int i = 0; i < BandCount; i++) {
        if (![bands[i] isKindOfClass:NSNumber.class]) return nil;
        double v = bands[i].doubleValue;
        if (!isfinite(v) || v < 0 || v > 1) return nil;
        bars[i] = (uint8_t)lrint(v * MeterSteps);
    }
    NSMutableData *raw = [NSMutableData dataWithLength:ScreenW * ScreenH * sizeof(RGB)];
    RGB *pixels = raw.mutableBytes;
    RGB bg = {9,11,23}, track = {31,34,52};
    RGB ink = left ? (RGB){145,216,255} : (RGB){255,186,142};
    RGB middle = left ? (RGB){104,151,255} : (RGB){249,126,122};
    RGB bottom = left ? (RGB){110,100,198} : (RGB){183,95,155};
    fillRect(pixels, 0, 0, ScreenW, ScreenH, bg);
    const uint8_t glyphL[7] = {16,16,16,16,16,16,31};
    const uint8_t glyphR[7] = {30,17,17,30,20,18,17};
    const uint8_t *glyph = left ? glyphL : glyphR;
    for (int y = 0; y < 7; y++)
        for (int x = 0; x < 5; x++)
            if (glyph[y] & (1 << (4-x))) fillRect(pixels, 9+x*4, 4+y*4, 4, 4, ink);
    for (int i = 0; i < BandCount; i++) {
        int x = 9 + i*9;
        fillRect(pixels, x, 119, 7, 1, track);
        for (int j = 0; j < bars[i]; j++) {
            RGB color = j < 5 ? bottom : (j < 11 ? middle : ink);
            fillRect(pixels, x, 114-j*5, 7, 4, color);
        }
    }
    size_t bound = ZSTD_compressBound(raw.length);
    NSMutableData *compressed = [NSMutableData dataWithLength:bound];
    size_t written = ZSTD_compress(compressed.mutableBytes,bound,raw.bytes,raw.length,3);
    // A low bandwidth ceiling also bounds RFCOMM occupation if the artwork changes.
    if (ZSTD_isError(written) || written > 4096) return nil;
    compressed.length = written;
    uint32_t beLength = CFSwapInt32HostToBig((uint32_t)written);
    uint8_t header[10] = {0x25,1,3,0xe8,8,10};
    memcpy(header + 6,&beLength,4);
    NSMutableData *payload = [NSMutableData dataWithBytes:header length:sizeof header];
    [payload appendData:compressed];
    return payload;
}
static NSArray<NSData *> *transferPackets(NSData *payload) {
    uint32_t length = CFSwapInt32HostToLittle((uint32_t)payload.length);
    uint8_t start[5] = {0};
    memcpy(start+1,&length,4);
    NSMutableArray *packets = [NSMutableArray arrayWithObject:messageFrame([NSData dataWithBytes:start length:5])];
    for (NSUInteger off = 0; off < payload.length; off += 256) {
        uint8_t header[7] = {1};
        memcpy(header+1,&length,4);
        uint16_t seq = CFSwapInt16HostToLittle((uint16_t)(off / 256));
        memcpy(header+5,&seq,2);
        NSMutableData *body = [NSMutableData dataWithBytes:header length:sizeof header];
        [body appendBytes:(const uint8_t *)payload.bytes+off length:MIN(256,payload.length-off)];
        [packets addObject:messageFrame(body)];
    }
    return packets;
}

@interface MiniScreenJob : NSObject <IOBluetoothRFCOMMChannelDelegate>
@property(nonatomic,strong) IOBluetoothDevice *device;
@property(nonatomic,strong) IOBluetoothRFCOMMChannel *channel;
@property(nonatomic,strong) NSArray<NSData *> *packets;
@property(nonatomic) NSUInteger packetIndex, streamOffset, writeToken;
@property(nonatomic) BOOL requested, acknowledged, awaitingWrite, finalSegmentSubmitted;
@property(nonatomic,strong) NSMutableData *received;
@property(nonatomic,copy) void (^finished)(NSString *error);
@property(nonatomic) NSUInteger stage, deadline;
- (void)begin:(NSString *)address payload:(NSData *)payload completion:(void (^)(NSString *error))completion;
- (void)complete:(NSString *)error;
@end

@implementation MiniScreenJob

- (void)complete:(NSString *)error {
    if (!self.finished) return;
    void (^callback)(NSString *) = self.finished;
    self.finished = nil;
    self.deadline++;
    [self.channel setDelegate:nil];
    [self.channel closeChannel]; // Release only our RFCOMM stream. Keep ACL/audio connected.
    self.channel = nil;
    callback(error);
}
- (void)armTimeout:(double)seconds error:(NSString *)error {
    NSUInteger token = ++self.deadline;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.finished && self.deadline == token) [self complete:error];
    });
}
- (void)begin:(NSString *)address payload:(NSData *)payload completion:(void (^)(NSString *))completion {
    self.finished = completion;
    self.device = pairedMini(address);
    if (!self.device.isConnected) { [self complete:@"蓝牙屏幕未连接"]; return; }
    // MiniToo advertises two JL_SPP records. The display protocol belongs specifically to port 1.
    BOOL supportsScreen = NO;
    for (IOBluetoothSDPServiceRecord *record in self.device.services) {
        BluetoothRFCOMMChannelID ch = 0;
        if ([record.getServiceName isEqualToString:@"JL_SPP"] && [record getRFCOMMChannelID:&ch] == kIOReturnSuccess && ch == 1) {
            supportsScreen = YES;
            break;
        }
    }
    if (!supportsScreen) { [self complete:@"未发现 MiniToo 屏幕控制服务，请重新连接音箱蓝牙"]; return; }
    self.packets = transferPackets(payload);
    self.received = [NSMutableData data];
    [self armTimeout:6 error:@"打开蓝牙屏幕通道超时"];
    IOBluetoothRFCOMMChannel *channel = nil;
    IOReturn status = [self.device openRFCOMMChannelAsync:&channel withChannelID:1 delegate:self];
    if (status != kIOReturnSuccess || !channel) {
        [self complete:[NSString stringWithFormat:@"无法打开屏幕通道 (%08x)", (unsigned)status]];
        return;
    }
    self.channel = channel;
}
- (void)advance {
    if (!self.finished || self.awaitingWrite) return;
    if (self.packetIndex == 1 && !self.requested) return;
    if (self.packetIndex >= self.packets.count) {
        if (self.acknowledged) [self complete:nil];
        return;
    }
    NSData *packet = self.packets[self.packetIndex];
    NSUInteger size = MIN(packet.length-self.streamOffset, self.channel.getMTU);
    if (!size) { [self complete:@"屏幕蓝牙通道不可用"]; return; }
    const uint8_t *data = packet.bytes;
    NSUInteger offset = self.streamOffset;
    self.streamOffset += size;
    self.finalSegmentSubmitted = self.packetIndex+1 == self.packets.count && self.streamOffset == packet.length;
    self.awaitingWrite = YES;
    self.writeToken++;
    IOReturn status = [self.channel writeAsync:(void *)(data+offset) length:(UInt16)size refcon:(void *)(uintptr_t)self.writeToken];
    if (status != kIOReturnSuccess) [self complete:[NSString stringWithFormat:@"蓝牙数据发送失败 (%08x)",(unsigned)status]];
}
- (void)rfcommChannelWriteComplete:(IOBluetoothRFCOMMChannel *)channel refcon:(void *)ref status:(IOReturn)status {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.finished || self.channel != channel || !self.awaitingWrite || self.writeToken != (uintptr_t)ref) return;
        self.awaitingWrite = NO;
        if (status != kIOReturnSuccess) { [self complete:@"音箱数据包发送失败"]; return; }
        if (self.streamOffset == self.packets[self.packetIndex].length) {
            self.packetIndex++;
            self.streamOffset = 0;
            if (self.packetIndex > 1 && self.packetIndex < self.packets.count) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ [self advance]; });
                return;
            }
        }
        [self advance];
    });
}
- (void)rfcommChannelWriteComplete:(IOBluetoothRFCOMMChannel *)channel refcon:(void *)ref status:(IOReturn)status bytesWritten:(size_t)length {
    [self rfcommChannelWriteComplete:channel refcon:ref status:status];
}
- (void)rfcommChannelOpenComplete:(IOBluetoothRFCOMMChannel *)channel status:(IOReturn)status {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.finished || channel != self.channel || self.stage) return;
        if (status != kIOReturnSuccess) { [self complete:@"音箱拒绝屏幕连接"]; return; }
        // The control service can signal open before the screen firmware is ready.
        // The previous MiniToo uploader needed a short settling interval on real units.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (!self.finished || self.stage || channel != self.channel) return;
            self.stage = 1;
            [self armTimeout:4 error:@"音箱未请求图像数据"];
            [self advance];
        });
    });
}
- (void)rfcommChannelData:(IOBluetoothRFCOMMChannel *)channel data:(void *)ptr length:(size_t)length {
    NSData *piece = [NSData dataWithBytes:ptr length:length];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.finished || channel != self.channel || !self.stage) return;
        [self.received appendData:piece];
        // These full checksummed replies distinguish actual sink ACK from local write completion.
        const uint8_t req[] = {1,7,0,4,0x8b,0x55,0,1,0xec,0,2};
        const uint8_t ack[] = {1,9,0,4,0xbd,0x55,0x13,1,5,0,0x38,1,2};
        NSData *signature = self.stage == 1 ? [NSData dataWithBytes:req length:sizeof req]
                                           : [NSData dataWithBytes:ack length:sizeof ack];
        if ([self.received rangeOfData:signature options:0 range:NSMakeRange(0,self.received.length)].location == NSNotFound) {
            if (self.received.length > 1024) [self.received replaceBytesInRange:NSMakeRange(0,self.received.length - signature.length) withBytes:NULL length:0];
            return;
        }
        if (self.stage == 1) {
            self.stage = 2;
            [self.received setLength:0];
            [self armTimeout:5 error:@"音箱未确认画面"];
            self.requested = YES;
            // Some drivers deliver the peripheral response before the local completion.
            if (!self.packetIndex && self.streamOffset == self.packets[0].length) {
                self.packetIndex = 1; self.streamOffset = 0; self.awaitingWrite = NO;
            }
            [self advance];
        } else if (self.finalSegmentSubmitted) {
            self.acknowledged = YES;
            [self complete:nil];
        }
    });
}
- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)channel {
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.finished && channel == self.channel) [self complete:@"屏幕连接已断开"]; });
}
@end

#import "BeijingTime.inc"
@implementation ScreenLabels

+ (NSArray<NSDictionary *> *)pairedScreens {
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    for (IOBluetoothDevice *device in [IOBluetoothDevice pairedDevices]) {
        NSString *address = canonical(device.addressString);
        if (!address || !isMiniTooName(device.name)) continue;
        NSString *suffix = [[address substringFromIndex:12] stringByReplacingOccurrencesOfString:@":" withString:@""];
        [items addObject:@{@"address":address, @"name":device.name, @"connected":@(device.isConnected), @"suffix":suffix}];
    }
    return [items sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult state = [b[@"connected"] compare:a[@"connected"]];
        return state == NSOrderedSame ? [a[@"address"] compare:b[@"address"]] : state;
    }];
}
+ (NSString *)addressForAudioUID:(NSString *)uid {
    NSString *candidate = uid;
    for (NSString *suffix in @[@":output", @":input"]) {
        if ([uid.lowercaseString hasSuffix:suffix]) { candidate = [uid substringToIndex:uid.length-suffix.length]; break; }
    }
    NSString *address = canonical(candidate);
    return address && pairedMini(address) ? address : nil;
}
// Only one pair owns the control streams at a time. All ownership is on the main queue.
static BOOL pairBusy;
+ (void)sendBeijingTimeLeftUID:(NSString *)left rightUID:(NSString *)right
                       current:(BOOL (^)(void))current completion:(void (^)(BOOL,NSString *))completion {
    NSAssert(NSThread.isMainThread,@"control channel ownership");
    if(pairBusy) { completion(NO,@"小屏正在传输，跳过机身对时"); return; }
    NSString *l=[self addressForAudioUID:left], *r=[self addressForAudioUID:right];
    if (!l || !r || [l isEqual:r]) { completion(NO,@"未找到两只独立的 MiniToo"); return; }
    pairBusy=YES;
    MiniTimeJob *job=[MiniTimeJob new];
    job.current=current;
    job.done=^(BOOL ok,NSString *message) { pairBusy=NO; completion(ok,message); };
    [job beginLeft:pairedMini(l) right:pairedMini(r)];
}
static MiniScreenJob *activeSpectrum;
static NSUInteger spectrumGeneration;
typedef void (^PairCompletion)(BOOL leftACK, BOOL rightACK, NSString *message);

+ (void)cancelSpectrum {
    void (^cancel)(void) = ^{
        spectrumGeneration++;
        [activeSpectrum complete:@"频谱已停止"];
    };
    if ([NSThread isMainThread]) cancel(); else dispatch_async(dispatch_get_main_queue(),cancel);
}
+ (void)sendPairLeft:(NSString *)leftAddress right:(NSString *)rightAddress
         leftPayload:(NSData *)leftPayload rightPayload:(NSData *)rightPayload
            spectrum:(BOOL)spectrum completion:(PairCompletion)completion {
    NSString *l = canonical(leftAddress), *r = canonical(rightAddress);
    if (!l || !r || [l isEqual:r] || !pairedMini(l) || !pairedMini(r)) {
        completion(NO, NO, @"请选择两台不同的已配对 MiniToo 屏幕。"); return;
    }
    if (pairBusy) { completion(NO, NO, @"正在发送上一组屏幕画面。"); return; }
    // Frame deduplication belongs to the controller's current capture only.
    // A new session cannot claim a previous device connection's acknowledgment.
    pairBusy = YES;
    MiniScreenJob *left = [MiniScreenJob new];
    if (spectrum) activeSpectrum = left;
    NSUInteger generation = spectrumGeneration;
    [left begin:l payload:leftPayload completion:^(NSString *leftError) {
        if (spectrum && (leftError || generation != spectrumGeneration)) {
            pairBusy = NO;
            activeSpectrum = nil;
            completion(NO, NO, leftError ?: @"频谱已停止"); return;
        }
        MiniScreenJob *right = [MiniScreenJob new];
        if (spectrum) activeSpectrum = right;
        [right begin:r payload:rightPayload completion:^(NSString *rightError) {
            pairBusy = NO;
            activeSpectrum = nil;
            NSString *message = [NSString stringWithFormat:@"左屏%@，右屏%@。",
                leftError ?: @"已确认 L", rightError ?: @"已确认 R"];
            completion(!leftError, !rightError, message);
        }];
    }];
}
+ (void)sendLeft:(NSString *)leftAddress right:(NSString *)rightAddress completion:(PairCompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self sendPairLeft:leftAddress right:rightAddress
               leftPayload:[NSData dataWithBytes:LeftArtwork length:sizeof LeftArtwork]
              rightPayload:[NSData dataWithBytes:RightArtwork length:sizeof RightArtwork]
                  spectrum:NO completion:completion];
    });
}
+ (void)sendSpectrumLeft:(NSString *)leftAddress right:(NSString *)rightAddress
               leftBands:(NSArray<NSNumber *> *)leftBands rightBands:(NSArray<NSNumber *> *)rightBands
              completion:(PairCompletion)completion {
    NSArray *l = [leftBands copy], *r = [rightBands copy];
    void (^send)(void) = ^{
        NSData *left = spectrumPayload(l,YES), *right = spectrumPayload(r,NO);
        if (!left || !right) { completion(NO,NO,@"频谱数据无效或画面超过传输限制。"); return; }
        [self sendPairLeft:leftAddress right:rightAddress leftPayload:left rightPayload:right spectrum:YES completion:completion];
    };
    if ([NSThread isMainThread]) send(); else dispatch_async(dispatch_get_main_queue(),send);
}
@end
