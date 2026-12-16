package studio.jiayu.minitoo.stereopair;

import java.io.*;
import java.nio.file.*;
import java.util.*;
import java.security.MessageDigest;

public final class PairingTests {
    static final byte[] REQUEST=bytes("010700048b550001ec0002"), ACK=bytes("01090004bd5513010500380102");
    static byte[] bytes(String hex){return HexFormat.of().parseHex(hex);}
    static final class Stream extends InputStream {
        final Queue<Byte> pending=new ArrayDeque<>();
        int fragment=2;
        void enqueue(byte[] p) {for(byte b:p) pending.add(b);}
        @Override public int available() {return pending.size();}
        @Override public int read() {return pending.isEmpty()?-1:pending.remove()&255;}
        @Override public int read(byte[] b,int offset,int count) {
            if(pending.isEmpty()) return -1;
            int n=Math.min(Math.min(count,fragment),pending.size());
            for(int i=0;i<n;i++) b[offset+i]=pending.remove();
            return n;
        }
    }
    static void run(byte[] raw, int fault) throws InterruptedException {
        Stream in=new Stream();
        in.enqueue(ACK); in.enqueue(REQUEST);
        if(fault==4) in.fragment=100;
        List<PanelProtocol.Stage> events=new ArrayList<>();
        int[] total={0};
        OutputStream out=new OutputStream() {
            @Override public void write(int b){throw new AssertionError();}
            @Override public void write(byte[] b,int offset,int count) {
                int part=total[0]++-1;
                assert b[0]==1 && b[b.length-1]==2 && b[3]==(byte)0x8b;
                assert (b[1]&255)+(b[2]&255)*256==count-4;
                assert (b[5]&255)+(b[6]&255)*256==raw.length;
                int sum=0;
                for(int i=1;i<b.length-3;i++) sum+=b[i]&255;
                assert (sum&65535)==(b[b.length-3]&255)+(b[b.length-2]&255)*256;
                in.enqueue(bytes("ab010002"));
                if(part<0) {
                    assert b[4]==0 && count==12;
                    if(fault!=1) in.enqueue(REQUEST);
                    in.enqueue(ACK);
                } else {
                    assert b[4]==1 && (b[9]&255)+(b[10]&255)*256==part;
                    assert Arrays.equals(raw,part*256,Math.min(raw.length,(part+1)*256),b,11,b.length-3);
                    if((part+1)*256>=raw.length) {
                        byte[] reply=ACK.clone();
                        if(fault==2) reply[10]^=1;
                        if(fault==0 || fault==2) in.enqueue(reply);
                    }
                }
            }
        };
        try {
            PanelProtocol.send(raw,in,out,(stage,timeout)->{ assert timeout>0; events.add(stage); });
            assert fault==0;
            assert total[0]==1+(raw.length+255)/256;
            assert events.equals(List.of(PanelProtocol.Stage.REQUEST,PanelProtocol.Stage.IMAGE));
        } catch(IOException e) {
            assert fault!=0;
            assert total[0]==(fault==1?1:1+(raw.length+255)/256);
        }
    }
    public static void main(String[] args) throws Exception {
        // Synthetic locally administered test addresses only.
        String prefix=String.join(":", "02", "00", "00", "00");
        String a=prefix+":AA:01", b=prefix+":BB:02";
        PairSelection s=new PairSelection(a,a);
        assert !s.complete() && s.sideOf(a)==0;
        s.assign(1,b.toLowerCase(Locale.ROOT).replace(':','-'));
        assert s.complete() && b.equals(s.get(1));
        s.assign(0,b);
        assert b.equals(s.get(0)) && a.equals(s.get(1));
        s.swap(); assert s.sideOf(a)==0 && s.sideOf(b)==1;
        s.assign(1,null);
        assert !s.complete() && s.sideOf(b)==-1;
        assert PairSelection.canonical("invalid")==null;
        assert PairSelection.suffix(a).equals("00:AA:01");
        assert PairSelection.isMiniToo("STEPX MINI TOO") && PairSelection.isMiniToo("MiniToo");
        assert !PairSelection.isMiniToo("Other Audio Device") && !PairSelection.isMiniToo(null);
        byte[] l=Files.readAllBytes(Path.of("res/raw/left_art.bin"));
        byte[] r=Files.readAllBytes(Path.of("res/raw/right_art.bin"));
        MessageDigest sha=MessageDigest.getInstance("SHA-256");
        assert Arrays.equals(sha.digest(l),bytes("05289e71a1255c9635b4f1379f6e2e068eb1128904e299d3931d264cb7ad53f3"));
        assert Arrays.equals(sha.digest(r),bytes("816745af55237a73f05ede7771d8cb207392d2d3b796c453e51b728e33d35696"));
        assert Arrays.equals(PanelProtocol.packet(l,-1),bytes("0108008b003b000000ce0002"));
        byte[] longFrame=new byte[588]; Arrays.fill(longFrame,(byte)255);
        for(byte[] payload:new byte[][]{l,r,longFrame}) for(int fault=0;fault<5;fault++) run(payload,fault);
        System.out.println("OK · PairSelection + 15 image/handshake cases");
    }
}
