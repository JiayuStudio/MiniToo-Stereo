#import "MIDIPair.h"
#import <IOKit/IOKitLib.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/file.h>
#import <sys/sysctl.h>
#import <fcntl.h>
#import <unistd.h>
#import <math.h>

#define Global kAudioObjectPropertyScopeGlobal
#define Out kAudioObjectPropertyScopeOutput
#define System kAudioObjectSystemObject

static OSStatus readHAL(AudioObjectID id, UInt32 sel, UInt32 scope, void *value, UInt32 size) {
    AudioObjectPropertyAddress address = {sel, scope, kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyData(id, &address, 0, NULL, &size, value);
}
static OSStatus writeHAL(AudioObjectID id, UInt32 sel, UInt32 scope, const void *value, UInt32 size) {
    AudioObjectPropertyAddress address = {sel, scope, kAudioObjectPropertyElementMain};
    return AudioObjectSetPropertyData(id, &address, 0, NULL, size, value);
}
static id cfHAL(AudioObjectID dev, UInt32 sel) {
    CFTypeRef value = NULL;
    if (readHAL(dev, sel, Global, &value, sizeof(value))) return nil;
    return CFBridgingRelease(value);
}
static NSData *dataHAL(AudioObjectID dev, UInt32 sel, UInt32 scope) {
    AudioObjectPropertyAddress a = {sel, scope, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &size) || !size) return nil;
    NSMutableData *value = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, value.mutableBytes)) return nil;
    value.length = size;
    return value;
}
static UInt32 uintHAL(AudioObjectID dev, UInt32 sel) {
    UInt32 value = 0;
    readHAL(dev, sel, Global, &value, sizeof(value));
    return value;
}
static Float64 rateHAL(AudioObjectID dev) {
    Float64 rate = 0;
    readHAL(dev, kAudioDevicePropertyNominalSampleRate, Global, &rate, sizeof(rate));
    return rate;
}
static AudioDeviceID lookup(NSString *uid) {
    if (!uid.length) return 0;
    CFStringRef key = (__bridge CFStringRef)uid;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, Global, 0};
    AudioDeviceID device = 0;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(System, &a, sizeof(key), &key, &size, &device)) return 0;
    return device;
}
static UInt32 channels(AudioDeviceID dev) {
    NSData *data = dataHAL(dev, kAudioDevicePropertyStreamConfiguration, Out);
    if (data.length < offsetof(AudioBufferList, mBuffers)) return 0;
    const AudioBufferList *buffers = data.bytes;
    if (buffers->mNumberBuffers > (data.length - offsetof(AudioBufferList, mBuffers)) / sizeof(AudioBuffer)) return 0;
    UInt32 total = 0;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) total += buffers->mBuffers[i].mNumberChannels;
    return total;
}
static NSString *pairUID(NSString *left, NSString *right, BOOL wired) {
    NSArray *keys = [@[left, right] sortedArrayUsingSelector:@selector(compare:)];
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:keys options:0 error:NULL];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
    NSMutableString *suffix = [NSMutableString string];
    for (int i = 0; i < 12; ++i) [suffix appendFormat:@"%02x", hash[i]];
    return [NSString stringWithFormat:@"com.jiayustudio.minitoo.midi.%@.%@", wired ? @"usb" : @"bt", suffix];
}
static AudioDeviceID failure(NSError **error, NSString *detail) {
    if (error) *error = [NSError errorWithDomain:@"MiniToo.MIDIPair" code:1 userInfo:@{NSLocalizedDescriptionKey:detail}];
    return 0;
}
static BOOL transportOK(AudioDeviceID d, BOOL wired) {
    UInt32 t = uintHAL(d, kAudioDevicePropertyTransportType);
    return wired ? t == kAudioDeviceTransportTypeUSB :
        (t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE);
}
// ActiveSubDeviceList contains physical AudioDevices. The individual drift controls
// belong to the aggregate's owned AudioSubDevice objects, matched by their device UID.
static AudioObjectID driftControl(AudioDeviceID aggregate, NSString *uid) {
    NSData *owned = dataHAL(aggregate,kAudioObjectPropertyOwnedObjects,Global);
    const AudioObjectID *ids = owned.bytes;
    for (NSUInteger i=0; i<owned.length/sizeof(*ids); i++) {
        if (uintHAL(ids[i],kAudioObjectPropertyClass) == kAudioSubDeviceClassID &&
            [cfHAL(ids[i],kAudioDevicePropertyDeviceUID) isEqual:uid]) return ids[i];
    }
    return kAudioObjectUnknown;
}
static BOOL liveDrift(AudioDeviceID aggregate, NSString *uid, UInt32 *value) {
    AudioObjectID control = driftControl(aggregate,uid);
    return control && readHAL(control,kAudioSubDevicePropertyDriftCompensation,Global,value,sizeof(*value)) == noErr;
}
static BOOL readyMembers(AudioDeviceID agg, NSArray<NSString *> *order) {
    if (order.count != 2 || ![cfHAL(agg, kAudioAggregateDevicePropertyFullSubDeviceList) isEqual:order]) return NO;
    if (![cfHAL(agg, kAudioAggregateDevicePropertyMainSubDevice) isEqual:order[0]]) return NO;
    NSData *data = dataHAL(agg, kAudioAggregateDevicePropertyActiveSubDeviceList, Global);
    if (data.length != sizeof(AudioDeviceID) * 2) return NO;
    const AudioDeviceID *devices = data.bytes;
    NSDictionary *composition = cfHAL(agg, kAudioAggregateDevicePropertyComposition);
    NSArray *members = composition[@kAudioAggregateDeviceSubDeviceListKey];
    if (members.count != 2 || [composition[@kAudioAggregateDeviceIsPrivateKey] boolValue] ||
        ![members[1][@kAudioSubDeviceDriftCompensationKey] boolValue]) return NO;
    for (NSUInteger i = 0; i < 2; ++i) {
        if (![cfHAL(devices[i], kAudioDevicePropertyDeviceUID) isEqual:order[i]] ||
            ![members[i][@kAudioSubDeviceUIDKey] isEqual:order[i]]) return NO;
    }
    UInt32 live = 0;
    return liveDrift(agg,order[1],&live) && live != 0;
}
static BOOL waitStereo(AudioDeviceID d, const UInt32 wanted[2]) {
    for (int i = 0; i < 20; ++i) {
        UInt32 current[2] = {0,0};
        if (!readHAL(d, kAudioDevicePropertyPreferredChannelsForStereo, Out, current, sizeof(current)) &&
            !memcmp(current, wanted, sizeof(current))) return YES;
        [NSThread sleepForTimeInterval:.02];
    }
    return NO;
}

// A layout-aware client can consult the labels even when the device exposes four channels.
static NSData *speakerLayout(UInt32 count, const UInt32 stereo[2]) {
    NSMutableData *data = [NSMutableData dataWithLength:offsetof(AudioChannelLayout, mChannelDescriptions) +
        (NSUInteger)count * sizeof(AudioChannelDescription)];
    AudioChannelLayout *layout = data.mutableBytes;
    layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
    layout->mNumberChannelDescriptions = count;
    for (UInt32 i = 0; i < count; ++i) {
        layout->mChannelDescriptions[i].mChannelLabel = i + 1 == stereo[0] ? kAudioChannelLabel_Left :
                                                        i + 1 == stereo[1] ? kAudioChannelLabel_Right : kAudioChannelLabel_Unused;
    }
    return data;
}
static BOOL sameLabels(NSData *actual, NSData *expected) {
    if (!actual || actual.length != expected.length) return NO;
    const AudioChannelLayout *a = actual.bytes, *b = expected.bytes;
    if (a->mChannelLayoutTag != b->mChannelLayoutTag || a->mNumberChannelDescriptions != b->mNumberChannelDescriptions) return NO;
    for (UInt32 i = 0; i < b->mNumberChannelDescriptions; i++)
        if (a->mChannelDescriptions[i].mChannelLabel != b->mChannelDescriptions[i].mChannelLabel) return NO;
    return YES;
}
static NSString *modeName(BOOL wired) {
    return wired ? @"MiniToo 双箱立体声 USB" : @"MiniToo 双箱立体声 蓝牙";
}
static NSString *stableUID(BOOL wired) {
    return [@"com.jiayustudio.minitoo.midi." stringByAppendingString:wired ? @"usb.current" : @"bt.current"];
}
static CFStringRef modeKey(BOOL wired) { return wired ? CFSTR("ActiveUSBPair") : CFSTR("ActiveBluetoothPair"); }
static CFStringRef const midiDomain = CFSTR("com.jiayustudio.minitoo.public-midi");
static NSDictionary *savedAnchor(BOOL wired) {
    id value = CFBridgingRelease(CFPreferencesCopyAppValue(modeKey(wired), midiDomain));
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
// MiniToo units share a factory serial. AppleUSBAudioEngine uses it for just one
// device and uses a USB location ID for the other. Recover the serial member's
// location by elimination only when both physical ports and both audio outputs match.
static NSDictionary<NSString *,NSString *> *USBPortMapWithConnections(NSArray<NSString *> *uids, NSMutableDictionary *connections) {
    if (uids.count != 2) return nil;
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOUSBHostDevice"),&iterator) != KERN_SUCCESS) return nil;
    NSMutableDictionary<NSString *,NSString *> *physical = [NSMutableDictionary dictionary];
    io_object_t obj;
    while ((obj = IOIteratorNext(iterator))) {
        CFMutableDictionaryRef properties = NULL;
        if (IORegistryEntryCreateCFProperties(obj,&properties,kCFAllocatorDefault,0) == KERN_SUCCESS) {
            NSDictionary *props = CFBridgingRelease(properties);
            NSNumber *location = props[@"locationID"];
            NSString *serial = props[@"USB Serial Number"] ?: props[@"kUSBSerialNumberString"];
            if ([props[@"idVendor"] unsignedIntValue]==0x4c4a && [props[@"idProduct"] unsignedIntValue]==0x4e55 &&
                location.unsignedIntValue && [serial isKindOfClass:NSString.class] && serial.length) {
                NSString *port=[NSString stringWithFormat:@"%x",location.unsignedIntValue];
                physical[port]=serial.lowercaseString;
                uint64_t entry=0;
                if (connections && IORegistryEntryGetRegistryEntryID(obj,&entry)==KERN_SUCCESS)
                    connections[port]=[NSString stringWithFormat:@"%@:%llx",port,(unsigned long long)entry];
            }
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(iterator);
    if (physical.count != 2) return nil;
    NSMutableDictionary *mapping = [NSMutableDictionary dictionary];
    NSString *unknown = nil;
    for (NSString *uid in uids) {
        NSArray *parts = [uid componentsSeparatedByString:@":"];
        if (parts.count < 4 || ![uid hasPrefix:@"AppleUSBAudioEngine:Jieli Technology:"] || ![parts.lastObject isEqual:@"2"]) return nil;
        NSString *token = [parts[parts.count-2] lowercaseString];
        if (physical[token]) mapping[uid] = token;
        else if (!unknown && [physical.allValues containsObject:token]) unknown = uid;
        else return nil;
    }
    if (unknown && mapping.count == 1) {
        for (NSString *port in physical)
            if (![mapping.allValues containsObject:port]) { mapping[unknown] = port; break; }
    }
    return mapping.count==2 && [NSSet setWithArray:mapping.allValues].count==2 ? mapping : nil;
}

static NSDictionary *USBPortMap(NSArray *uids) {
    return USBPortMapWithConnections(uids,nil);
}
static NSArray<NSString *> *liveDivoomUSBOutputs(void) {
    NSData *list=dataHAL(System,kAudioHardwarePropertyDevices,Global);
    const UInt32 *ids=list.bytes;
    NSMutableArray *result=[NSMutableArray array];
    for (NSUInteger i=0; i<list.length/sizeof(*ids); i++) {
        AudioDeviceID d=ids[i];
        if (transportOK(d,YES) && channels(d)==2 && uintHAL(d,kAudioDevicePropertyDeviceIsAlive) &&
            [cfHAL(d,kAudioObjectPropertyName) isEqual:@"Divoom Audio"]) {
            NSString *uid=cfHAL(d,kAudioDevicePropertyDeviceUID);
            if (uid) [result addObject:uid];
        }
    }
    return result.count==2 ? [result sortedArrayUsingSelector:@selector(compare:)] : nil;
}

static BOOL saveAnchor(BOOL wired, NSString *uid, NSArray *members, NSString *left, NSString *right) {
    NSMutableDictionary *record = [@{@"uid":uid, @"members":members, @"left":left, @"right":right} mutableCopy];
    if (wired) {
        NSDictionary *ports=USBPortMap(@[left,right]);
        if (ports) { record[@"leftPort"]=ports[left]; record[@"rightPort"]=ports[right]; }
        // Do not erase a trusted port pair while the USB registry is still settling.
        else if (savedAnchor(YES)[@"leftPort"] &&
                 [cfHAL(lookup(left), kAudioObjectPropertyName) isEqual:@"Divoom Audio"] &&
                 [cfHAL(lookup(right), kAudioObjectPropertyName) isEqual:@"Divoom Audio"]) return NO;
    }
    if ([savedAnchor(wired) isEqual:record]) return YES;
    CFPreferencesSetAppValue(modeKey(wired), (__bridge CFDictionaryRef)record, midiDomain);
    return CFPreferencesAppSynchronize(midiDomain);
}
static BOOL sameMembers(NSArray *order, NSString *left, NSString *right) {
    return [order isEqual:@[left,right]] || [order isEqual:@[right,left]];
}
static NSArray<NSString *> *usbRolesForPorts(NSDictionary *record, NSDictionary *map) {
    NSString *left = record[@"leftPort"], *right = record[@"rightPort"];
    if (map.count != 2 || !left.length || !right.length || [left isEqual:right]) return nil;
    NSArray *l = [map allKeysForObject:left], *r = [map allKeysForObject:right];
    if (l.count != 1 || r.count != 1) return nil;
    return @[l[0], r[0]];
}
static NSArray<NSString *> *usbStereoRoles(AudioDeviceID agg, NSArray *order) {
    UInt32 actual[2] = {0};
    if (order.count != 2 || readHAL(agg, kAudioDevicePropertyPreferredChannelsForStereo, Out, actual, sizeof(actual))) return nil;
    if (actual[0] == 1 && actual[1] == 3) return order;
    if (actual[0] == 3 && actual[1] == 1) return @[order[1], order[0]];
    return nil;
}
static BOOL validPairFormat(AudioDeviceID agg, NSArray *order) {
    if (!readyMembers(agg, order)) return NO;
    AudioDeviceID first = lookup(order[0]), second = lookup(order[1]);
    if (!first || !second || first == second || !uintHAL(first, kAudioDevicePropertyDeviceIsAlive) ||
        !uintHAL(second, kAudioDevicePropertyDeviceIsAlive)) return NO;
    UInt32 n1 = channels(first), n2 = channels(second);
    if ((n1 != 2 || n2 != 2) && [cfHAL(first, kAudioObjectPropertyName) isEqual:@"Divoom Audio"] &&
        [cfHAL(second, kAudioObjectPropertyName) isEqual:@"Divoom Audio"]) return NO;
    Float64 rate = rateHAL(agg);
    return n1 && n2 && channels(agg) == n1 + n2 && rate > 0 &&
           fabs(rate - rateHAL(first)) < 1 && fabs(rate - rateHAL(second)) < 1;
}
static BOOL validRoute(AudioDeviceID agg, NSArray *order, NSString *left, BOOL wired) {
    if (order.count != 2 || !(wired ? validPairFormat(agg, order) : readyMembers(agg, order))) return NO;
    UInt32 firstCount = channels(lookup(order[0]));
    BOOL leftFirst = [order[0] isEqual:left];
    UInt32 wanted[2] = {leftFirst ? 1 : firstCount + 1, leftFirst ? firstCount + 1 : 1};
    UInt32 actual[2] = {0};
    if (!firstCount || readHAL(agg, kAudioDevicePropertyPreferredChannelsForStereo, Out, actual, sizeof(actual)) ||
        memcmp(actual, wanted, sizeof(actual))) return NO;
    if (!wired) return YES;
    AudioObjectPropertyAddress layout = {kAudioDevicePropertyPreferredChannelLayout, Out, kAudioObjectPropertyElementMain};
    if (!AudioObjectHasProperty(agg, &layout)) return YES;
    return sameLabels(dataHAL(agg, layout.mSelector, Out), speakerLayout(channels(agg), wanted));
}
static BOOL stockStructure(AudioDeviceID dev, NSArray *order) {
    NSDictionary *desc = cfHAL(dev, kAudioAggregateDevicePropertyComposition);
    NSArray *members = desc[@kAudioAggregateDeviceSubDeviceListKey];
    if (order.count != 2 || members.count != 2 || [desc[@kAudioAggregateDeviceIsPrivateKey] boolValue] ||
        [desc[@kAudioAggregateDeviceIsStackedKey] boolValue] || [desc[@kAudioAggregateDeviceTapListKey] count] ||
        [desc[@kAudioAggregateDeviceClockDeviceKey] length] || ![desc[@kAudioAggregateDeviceMainSubDeviceKey] isEqual:order[0]]) return NO;
    return [members[0][@kAudioSubDeviceUIDKey] isEqual:order[0]] && [members[1][@kAudioSubDeviceUIDKey] isEqual:order[1]] &&
           ![members[0][@kAudioSubDeviceDriftCompensationKey] boolValue];
}
static BOOL stockComposition(AudioDeviceID dev, NSArray *order) {
    if (!stockStructure(dev,order)) return NO;
    NSDictionary *desc=cfHAL(dev,kAudioAggregateDevicePropertyComposition);
    return [desc[@kAudioAggregateDeviceSubDeviceListKey][1][@kAudioSubDeviceDriftCompensationKey] boolValue];
}
static BOOL originalLegacy(AudioDeviceID dev, BOOL wired) {
    NSArray *members = cfHAL(dev,kAudioAggregateDevicePropertyFullSubDeviceList);
    return members.count == 2 && [cfHAL(dev,kAudioDevicePropertyDeviceUID) isEqual:pairUID(members[0],members[1],wired)] &&
           [cfHAL(dev,kAudioObjectPropertyName) isEqual:modeName(wired)] && stockComposition(dev,members);
}
static AudioDeviceID currentAnchor(BOOL wired, NSString *left, NSString *right) {
    AudioDeviceID saved = lookup(savedAnchor(wired)[@"uid"]);
    if (saved) return saved;
    AudioDeviceID stable = lookup(stableUID(wired));
    if (stable) return stable;
    AudioDeviceID current = uintHAL(System,kAudioHardwarePropertyDefaultOutputDevice);
    if (originalLegacy(current,wired)) return current;
    AudioDeviceID matching = lookup(pairUID(left,right,wired));
    if (matching && originalLegacy(matching,wired)) return matching;
    NSData *all = dataHAL(System,kAudioHardwarePropertyDevices,Global);
    const AudioDeviceID *ids = all.bytes;
    for (NSUInteger i=0; i<all.length/sizeof(*ids); ++i)
        if (originalLegacy(ids[i],wired)) return ids[i];
    return 0;
}
static NSArray *subdevices(NSArray *order) {
    return @[@{@kAudioSubDeviceUIDKey:order[0], @kAudioSubDeviceDriftCompensationKey:@0},
             @{@kAudioSubDeviceUIDKey:order[1], @kAudioSubDeviceDriftCompensationKey:@1}];
}
static BOOL replaceComposition(AudioDeviceID agg, NSDictionary *description) {
    CFDictionaryRef value = (__bridge CFDictionaryRef)description;
    if (writeHAL(agg, kAudioAggregateDevicePropertyComposition, Global, &value, sizeof(value))) return NO;
    NSArray *expected = [description[@kAudioAggregateDeviceSubDeviceListKey] valueForKey:@kAudioSubDeviceUIDKey];
    for (int i=0; i<60; ++i) {
        if ([cfHAL(agg,kAudioAggregateDevicePropertyFullSubDeviceList) isEqual:expected] &&
            [cfHAL(agg,kAudioAggregateDevicePropertyComposition)[@kAudioAggregateDeviceMainSubDeviceKey] isEqual:description[@kAudioAggregateDeviceMainSubDeviceKey]]) return YES;
        [NSThread sleepForTimeInterval:.025];
    }
    return NO;
}
static BOOL archiveLegacyNames(AudioDeviceID keep, BOOL wired) {
    NSData *all = dataHAL(System,kAudioHardwarePropertyDevices,Global);
    const AudioDeviceID *ids = all.bytes;
    for (NSUInteger i=0; i<all.length/sizeof(*ids); ++i) {
        AudioDeviceID d = ids[i];
        if (d == keep || !originalLegacy(d,wired)) continue;
        if (d == uintHAL(System,kAudioHardwarePropertyDefaultOutputDevice) ||
            d == uintHAL(System,kAudioHardwarePropertyDefaultSystemOutputDevice) ||
            uintHAL(d,kAudioDevicePropertyDeviceIsRunningSomewhere)) return NO;
        NSString *uid = cfHAL(d,kAudioDevicePropertyDeviceUID);
        NSString *name = [NSString stringWithFormat:@"%@（历史端口 %@）",modeName(wired),[uid substringFromIndex:uid.length-6].uppercaseString];
        CFStringRef value = (__bridge CFStringRef)name;
        if (writeHAL(d,kAudioObjectPropertyName,Global,&value,sizeof(value))) return NO;
        BOOL renamed = NO;
        for (int t=0; t<20; t++) {
            if ([cfHAL(d,kAudioObjectPropertyName) isEqual:name]) { renamed=YES; break; }
            [NSThread sleepForTimeInterval:.02];
        }
        if (!renamed) return NO;
    }
    return YES;
}

static AudioDeviceID ensurePair(NSString *left, NSString *right, BOOL wired, NSError **error) {
    AudioDeviceID l = lookup(left), r = lookup(right);
    if (!l || !r || l == r || !uintHAL(l, kAudioDevicePropertyDeviceIsAlive) || !uintHAL(r, kAudioDevicePropertyDeviceIsAlive) ||
        !channels(l) || !channels(r) || !transportOK(l, wired) || !transportOK(r, wired))
        return failure(error, wired ? @"请先分别用 USB 数据线接入两台 USB 声卡模式的音箱，再选两个不同的 USB 输出。" :
                                      @"请先连接两台不同的蓝牙音箱，并分别选择它们的播放输出。");
    AudioDeviceID agg = currentAnchor(wired,left,right);
    NSString *uid = agg ? cfHAL(agg,kAudioDevicePropertyDeviceUID) : stableUID(wired);
    NSDictionary *priorComposition = nil;
    NSData *priorStereo = nil, *priorLayout = nil;
    BOOL created = !agg;
    NSArray *order = @[left, right];
    if (created) {
        NSArray *members = subdevices(order);
        NSDictionary *desc = @{@kAudioAggregateDeviceUIDKey:uid,
            @kAudioAggregateDeviceNameKey:modeName(wired),
            @kAudioAggregateDeviceSubDeviceListKey:members, @kAudioAggregateDeviceMainSubDeviceKey:left,
            @kAudioAggregateDeviceIsPrivateKey:@0, @kAudioAggregateDeviceIsStackedKey:@0};
        OSStatus status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)desc, &agg);
        if (status || !agg) return failure(error, [NSString stringWithFormat:@"创建公共聚合设备失败（%d）。", (int)status]);
    } else {
        NSArray *stored = cfHAL(agg, kAudioAggregateDevicePropertyFullSubDeviceList);
        NSDictionary *saved = savedAnchor(wired);
        BOOL known = [saved[@"uid"] isEqual:uid] ? [saved[@"members"] isEqual:stored] :
                     ([uid isEqual:stableUID(wired)] || originalLegacy(agg,wired));
        if (!known || ![cfHAL(agg,kAudioObjectPropertyName) isEqual:modeName(wired)] || !stockStructure(agg,stored))
            return failure(error, @"原聚合设备的名称、时钟或成员已被更改，请先在「音频 MIDI 设置」中核对。");
        BOOL samePair = sameMembers(stored,left,right);
        if (samePair) order = stored;
        if (!samePair) {
            if (dataHAL(agg,kAudioAggregateDevicePropertyActiveSubDeviceList,Global).length == 2 * sizeof(AudioDeviceID) && uintHAL(agg,kAudioDevicePropertyDeviceIsRunningSomewhere))
                return failure(error, @"原双箱设备仍在使用中，请先结束它的播放再更换成员。");
            priorComposition = cfHAL(agg,kAudioAggregateDevicePropertyComposition);
            priorStereo = dataHAL(agg,kAudioDevicePropertyPreferredChannelsForStereo,Out);
            priorLayout = dataHAL(agg,kAudioDevicePropertyPreferredChannelLayout,Out);
            NSMutableDictionary *next = priorComposition.mutableCopy;
            next[@kAudioAggregateDeviceSubDeviceListKey] = subdevices(order);
            next[@kAudioAggregateDeviceMainSubDeviceKey] = order[0];
            if (!replaceComposition(agg,next)) {
                if (!replaceComposition(agg,priorComposition))
                    return failure(error, @"更新端口失败，原聚合成员暂未恢复。请在「音频 MIDI 设置」检查设备。");
                return failure(error, @"系统暂未完成有线或蓝牙端口更新，原成员已恢复。");
            }
        }
    }

    NSString *problem = nil;
    BOOL ready = NO, touchedDrift = NO;
    UInt32 oldDrift = 0;
    UInt32 nLeft = channels(l), nRight = channels(r);
    for (int i = 0; i < 70; ++i) {
        UInt32 value = 0;
        if (!touchedDrift && liveDrift(agg,order[1],&value) && (!value || !stockComposition(agg,order))) {
            AudioObjectID control = driftControl(agg,order[1]);
            UInt32 enabled = 1;
            oldDrift = value;
            touchedDrift = control && writeHAL(control,kAudioSubDevicePropertyDriftCompensation,Global,&enabled,sizeof(enabled)) == noErr;
        }
        if (readyMembers(agg, order) && channels(agg) == nLeft + nRight &&
            rateHAL(agg) > 0 && fabs(rateHAL(agg) - rateHAL(l)) < 1 && fabs(rateHAL(agg) - rateHAL(r)) < 1) {
            ready = YES; break;
        }
        [NSThread sleepForTimeInterval:.035];
    }
    if (!ready) problem = @"公共聚合设备未就绪。请在「音频 MIDI 设置」检查两台音箱是否在线且支持相同采样率。";

    // Place the selected program channel on the first physical output of its member.
    BOOL leftFirst = [order.firstObject isEqual:left];
    UInt32 wanted[2] = {leftFirst ? 1 : nRight + 1, leftFirst ? nLeft + 1 : 1};
    UInt32 old[2] = {0,0};
    if (!problem && readHAL(agg, kAudioDevicePropertyPreferredChannelsForStereo, Out, old, sizeof(old)))
        problem = @"无法读取公共设备的立体声通道。";
    NSData *oldLayout = dataHAL(agg, kAudioDevicePropertyPreferredChannelLayout, Out);
    BOOL changedStereo = NO, changedLayout = NO;
    if (!problem && memcmp(old, wanted, sizeof(old))) {
        OSStatus status = writeHAL(agg, kAudioDevicePropertyPreferredChannelsForStereo, Out, wanted, sizeof(wanted));
        changedStereo = status == noErr;
        if (status || !waitStereo(agg, wanted)) {
            problem = [NSString stringWithFormat:@"系统未保存左右扬声器映射（%d）。", (int)status];
        }
    }
    if (!problem && oldLayout) {
        NSData *expected = speakerLayout(nLeft + nRight, wanted);
        if (!sameLabels(dataHAL(agg, kAudioDevicePropertyPreferredChannelLayout, Out), expected)) {
            OSStatus status = writeHAL(agg, kAudioDevicePropertyPreferredChannelLayout, Out, expected.bytes, (UInt32)expected.length);
            changedLayout = status == noErr;
            BOOL labelsOK = NO;
            if (!status) for (int i = 0; i < 20; i++) {
                if (sameLabels(dataHAL(agg, kAudioDevicePropertyPreferredChannelLayout, Out), expected)) {
                    labelsOK = YES; break;
                }
                [NSThread sleepForTimeInterval:.02];
            }
            if (!labelsOK || !waitStereo(agg, wanted))
                problem = [NSString stringWithFormat:@"系统未保存扬声器布局（%d）。", (int)status];
        }
    }
    if (!problem && wired && !validRoute(agg, order, left, YES))
        problem = @"USB 聚合的采样率、声道或扬声器布局未通过回读，请检查音频 MIDI 设置。";
    if (!problem && !archiveLegacyNames(agg,wired)) problem = @"旧双箱设备仍在使用或无法更名，未完成端口整理。";
    if (!problem && !saveAnchor(wired,uid,order,left,right)) problem = @"无法保存双箱设备的端口记录。";
    if (problem) {
        if (touchedDrift && !created && !priorComposition) {
            AudioObjectID control = driftControl(agg,order[1]);
            if (control) writeHAL(control,kAudioSubDevicePropertyDriftCompensation,Global,&oldDrift,sizeof(oldDrift));
        }
        if (created) AudioHardwareDestroyAggregateDevice(agg);
        else if (priorComposition) {
            if (!replaceComposition(agg,priorComposition)) problem = @"验证失败，原聚合成员暂未恢复，请在「音频 MIDI 设置」检查设备。";
            else {
                if (priorLayout.length) writeHAL(agg,kAudioDevicePropertyPreferredChannelLayout,Out,priorLayout.bytes,(UInt32)priorLayout.length);
                if (priorStereo.length) writeHAL(agg,kAudioDevicePropertyPreferredChannelsForStereo,Out,priorStereo.bytes,(UInt32)priorStereo.length);
            }
        } else {
            if (changedLayout) writeHAL(agg, kAudioDevicePropertyPreferredChannelLayout, Out, oldLayout.bytes, (UInt32)oldLayout.length);
            if (changedStereo) writeHAL(agg, kAudioDevicePropertyPreferredChannelsForStereo, Out, old, sizeof(old));
        }
        return failure(error, problem);
    }
    return agg;
}

@implementation MIDIPair
+ (NSString *)usbPortIdentityForUID:(NSString *)uid {
    return USBPortMap(liveDivoomUSBOutputs())[uid];
}
+ (NSString *)usbConnectionIdentityForUID:(NSString *)uid {
    NSMutableDictionary *connections=[NSMutableDictionary dictionary];
    NSString *port=USBPortMapWithConnections(liveDivoomUSBOutputs(),connections)[uid];
    if (!port || !connections[port]) return nil;
    static NSString *boot;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        char uuid[128]={0}; size_t size=sizeof(uuid);
        if (sysctlbyname("kern.bootsessionuuid",uuid,&size,NULL,0)==0 && size>1 && size<=sizeof(uuid))
            boot=[NSString stringWithUTF8String:uuid];
    });
    return boot ? [NSString stringWithFormat:@"%@:%@",boot,connections[port]] : nil;
}
+ (NSArray<NSString *> *)preferredUSBRolesForUIDs:(NSArray<NSString *> *)uids {
    if (uids.count != 2 || [uids[0] isEqual:uids[1]]) return nil;
    NSDictionary *record = savedAnchor(YES);
    NSArray *stored = record[@"members"];
    if (stored.count != 2) return nil;
    NSArray *ports = usbRolesForPorts(record, USBPortMap(uids));
    // Re-enumeration can move the shared serial to the other output. The old
    // aggregate's stereo numbers refer to its OLD members in that case.
    if (!sameMembers(stored, uids[0], uids[1])) return ports;
    if (ports && ![ports[0] isEqual:record[@"left"]]) return ports;
    if (!ports && (record[@"leftPort"] || record[@"rightPort"])) return nil;
    AudioDeviceID agg = lookup(record[@"uid"]);
    if (agg && [cfHAL(agg, kAudioAggregateDevicePropertyFullSubDeviceList) isEqual:stored] &&
        [cfHAL(agg, kAudioObjectPropertyName) isEqual:modeName(YES)] && stockStructure(agg, stored)) {
        NSArray *selected = usbStereoRoles(agg, stored);
        if (selected) return selected;
    }
    if (ports) return ports;
    NSString *left = record[@"left"], *right = record[@"right"];
    return left && right && sameMembers(stored, left, right) ? @[left, right] : nil;
}
+ (AudioDeviceID)existingLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired {
    if (!left.length || !right.length || [left isEqual:right]) return 0;
    AudioDeviceID agg = currentAnchor(wired,left,right);
    if (!agg) return 0;
    NSArray *order = cfHAL(agg, kAudioAggregateDevicePropertyFullSubDeviceList);
    if (!sameMembers(order, left, right) || (wired && !stockStructure(agg, order))) return 0;
    return validRoute(agg, order, left, wired) ? agg : 0;
}
+ (AudioDeviceID)ensureLeft:(NSString *)left right:(NSString *)right wired:(BOOL)wired error:(NSError **)error {
    if (!left.length || !right.length || [left isEqual:right]) return failure(error, @"请选择两个不同的输出设备。");
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"com.jiayustudio.minitoo.midi.lock"];
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, 0600);
    if (fd < 0 || flock(fd, LOCK_EX | LOCK_NB) != 0) {
        if (fd >= 0) close(fd);
        return failure(error, @"另一项聚合设备配置正在进行，请稍后再试。");
    }
    @try { return ensurePair(left, right, wired, error); }
    @finally { close(fd); }
}
+ (NSArray<NSString *> *)repairSelectedUSBIfNeeded {
    // Called by the UI heartbeat on the main thread. Only an already-selected route owns this recovery.
    static NSString *lastSignature = nil;
    static NSTimeInterval firstSeen = 0, lastTry = 0;
    static int attempts = 0;
    NSDictionary *record = savedAnchor(YES);
    AudioDeviceID agg = lookup(record[@"uid"]);
    if (!agg || agg != uintHAL(System,kAudioHardwarePropertyDefaultOutputDevice)) { lastSignature = nil; return nil; }
    NSArray *stored=cfHAL(agg,kAudioAggregateDevicePropertyFullSubDeviceList);
    if (stored.count != 2 || ![stored isEqual:record[@"members"]] || !stockStructure(agg,stored) ||
        ![cfHAL(agg,kAudioObjectPropertyName) isEqual:modeName(YES)]) { lastSignature=nil; return nil; }
    NSArray *uids=liveDivoomUSBOutputs();
    if (!uids) { lastSignature=nil; return nil; }
    BOOL changed = !sameMembers(uids,stored[0],stored[1]);
    if (changed && channels(lookup(stored[0])) && channels(lookup(stored[1]))) { lastSignature=nil; return nil; }
    NSArray *roles = [self preferredUSBRolesForUIDs:uids];
    if (roles.count != 2) { lastSignature=nil; return nil; }
    if (!changed && validRoute(agg, stored, roles[0], YES)) {
        // A valid manual inversion in Audio MIDI Setup is authoritative, including
        // on the next reconnection. Save the corresponding ports without HAL writes.
        if (![record[@"left"] isEqual:roles[0]] || ![record[@"right"] isEqual:roles[1]])
            saveAnchor(YES, record[@"uid"], stored, roles[0], roles[1]);
        lastSignature = nil;
        return nil;
    }
    NSString *signature=[@[record[@"uid"],roles[0],roles[1]] componentsJoinedByString:@"\n"];
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (![signature isEqual:lastSignature]) { lastSignature=signature; firstSeen=now; attempts=0; }
    if (now-firstSeen<2.0 || (attempts && now-lastTry<15) || attempts>=2) return nil;
    if (agg != uintHAL(System, kAudioHardwarePropertyDefaultOutputDevice) ||
        ![record isEqual:savedAnchor(YES)] || ![roles isEqual:[self preferredUSBRolesForUIDs:liveDivoomUSBOutputs()]]) {
        lastSignature = nil;
        return nil;
    }
    attempts++; lastTry=now;
    return [self ensureLeft:roles[0] right:roles[1] wired:YES error:NULL] ? roles : nil;
}
+ (BOOL)selectDevice:(AudioDeviceID)device error:(NSError **)error {
    NSString *uid = cfHAL(device, kAudioDevicePropertyDeviceUID);
    if (![uid hasPrefix:@"com.jiayustudio.minitoo.midi."] || !uintHAL(device, kAudioDevicePropertyDeviceIsAlive))
        return failure(error, @"选择的公共双箱设备已离线。");
    if (uintHAL(System, kAudioHardwarePropertyDefaultOutputDevice) == device) return YES;
    OSStatus status = writeHAL(System, kAudioHardwarePropertyDefaultOutputDevice, Global, &device, sizeof(device));
    if (!status) for (int i = 0; i < 30; ++i) {
        if (uintHAL(System, kAudioHardwarePropertyDefaultOutputDevice) == device) return YES;
        [NSThread sleepForTimeInterval:.02];
    }
    return failure(error, [NSString stringWithFormat:@"系统未切换到公共双箱设备（%d）。", (int)status]);
}
@end
