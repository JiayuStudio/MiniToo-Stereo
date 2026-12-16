// Offline regression: no device discovery, RFCOMM or audio playback.
#import "../Sources/ScreenLabels.m"

static void check(BOOL ok, const char *why) {
    if (!ok) { fprintf(stderr,"FAIL: %s\n",why); exit(1); }
}
int main(void) {
    @autoreleasepool {
        NSISO8601DateFormatter *iso=[NSISO8601DateFormatter new];
        NSData *clock=beijingPacket([iso dateFromString:@"2026-07-13T00:29:06Z"]);
        uint8_t known[]={1,11,0,0x18,26,20,7,13,8,29,6,1,0x91,0,2};
        check(clock.length==15 && !memcmp(clock.bytes,known,15),"raw MiniToo official capture and checksum");
        NSData *sun=beijingPacket([iso dateFromString:@"2026-07-11T16:00:00Z"]);
        const uint8_t *c=sun.bytes;
        check(c && c[6]==7 && c[7]==12 && !c[8] && !c[9] && !c[10] && !c[11],"Beijing midnight / Sunday");
        check(!beijingPacket([iso dateFromString:@"2099-12-31T16:00:00Z"]),"year bounds");
        puts("PASS MiniToo wall time: packet, calendar, Sunday and midnight Beijing.");
        for (int curve = 0; curve < 4; curve++) {
            NSMutableArray *bands = [NSMutableArray array];
            for (int i = 0; i < 16; i++)
                [bands addObject:@(curve == 0 ? 0 : curve == 1 ? (i == 0) : curve == 2 ? (i == 15) : (i%7)/6.)];
            for (int left = 0; left <= 1; left++) {
                NSData *payload = spectrumPayload(bands,left);
                const uint8_t *p = payload.bytes;
                check(payload.length > 10 && p[0] == 0x25 && p[1] == 1 && p[4] == 8 && p[5] == 10,"physical image header");
                uint32_t length; memcpy(&length,p+6,4); length=CFSwapInt32BigToHost(length);
                check(length == payload.length-10,"compressed byte length");
                NSMutableData *frame=[NSMutableData dataWithLength:160*128*3];
                check(ZSTD_decompress(frame.mutableBytes,frame.length,p+10,length)==frame.length,"Zstandard lossless frame");
                const RGB *pixels=frame.bytes; RGB bg=pixels[0];
                BOOL glyphTopRight = memcmp(&pixels[5*160+22],&bg,sizeof bg)!=0;
                check(glyphTopRight==!left,"distinct permanent L and R letters");
                for(int i=0;i<16;i++) {
                    int expected=(int)lrint([bands[i] doubleValue]*16);
                    for(int j=0;j<16;j++) {
                        BOOL lit=memcmp(&pixels[(115-j*5)*160+10+i*9],&bg,sizeof bg)!=0;
                        check(lit==(j<expected),"measured levels survive pixel rendering and compression");
                    }
                }
            }
        }
        NSMutableData *raw=[NSMutableData dataWithLength:729];
        for(NSUInteger i=0;i<raw.length;i++) ((uint8_t *)raw.mutableBytes)[i]=(uint8_t)(i%251);
        NSArray<NSData *> *parts=transferPackets(raw);check(parts.count==4,"one start, three chunks");
        NSMutableData *restored=[NSMutableData data];
        for(NSUInteger i=0;i<parts.count;i++) {
            NSData *d=parts[i];const uint8_t *p=d.bytes;size_t n=d.length;
            check(n>=12 && p[0]==1 && p[3]==0x8b && p[n-1]==2,"live-only display opcode and frame boundaries");
            check((size_t)(p[1]+(p[2]<<8))==n-4,"packet length");
            uint16_t sum=0;for(size_t j=1;j<n-3;j++)sum+=p[j];
            check(sum==(p[n-3]+(p[n-2]<<8)),"checksum");
            uint32_t total;memcpy(&total,p+5,4);check(CFSwapInt32LittleToHost(total)==raw.length,"total image length");
            if(i) {
                check(p[4]==1 && (NSUInteger)(p[9]+(p[10]<<8))==i-1 && n-14<=256, "sequence and chunk limit");
                [restored appendBytes:p+11 length:n-14];
            } else check(p[4]==0,"start packet");
        }
        check([raw isEqual:restored],"multi-packet byte-exact reconstruction");
        check(!spectrumPayload(@[@1],YES),"invalid data is rejected");
        puts("PASS: 8 decoded left/right spectrum frames, all 16 bars and permanent glyphs, checksummed 3-chunk transfer.");
    }
}
