package studio.jiayu.minitoo.stereopair;

import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/** Static 160 x 128 screen frames. Matches ScreenLabels.m, including the full signed-off replies. */
final class PanelProtocol {
    private static final byte[] REQUEST = {1,7,0,4,(byte)0x8b,0x55,0,1,(byte)0xec,0,2};
    private static final byte[] ACK = {1,9,0,4,(byte)0xbd,0x55,0x13,1,5,0,0x38,1,2};
    enum Stage { CONNECT, REQUEST, IMAGE }
    interface Deadline { void arm(Stage stage, int milliseconds) throws IOException; }

    static byte[] packet(byte[] payload, int part) {
        int offset = part < 0 ? 0 : 256*part;
        int count = part < 0 ? 0 : Math.min(payload.length-offset,256);
        if (payload.length == 0 || part < -1 || offset >= payload.length || part > 65535)
            throw new IllegalArgumentException();
        int body = part < 0 ? 5 : count+7;
        byte[] frame = new byte[body+7];
        frame[0] = 1;
        frame[1] = (byte)(body+3);
        frame[2] = (byte)((body+3) >>> 8);
        frame[3] = (byte)0x8b;
        frame[4] = (byte)(part < 0 ? 0 : 1);
        for (int i=0;i<4;i++) frame[5+i]=(byte)(payload.length >>> (8*i));
        if (part>=0) {
            frame[9]=(byte)part;
            frame[10]=(byte)(part >>> 8);
            System.arraycopy(payload,offset,frame,11,count);
        }
        int checksum=0;
        for (int i=1;i<frame.length-3;i++) checksum+=frame[i] & 255;
        frame[frame.length-3]=(byte)checksum;
        frame[frame.length-2]=(byte)(checksum >>> 8);
        frame[frame.length-1]=2;
        return frame;
    }
    private static void await(InputStream in, byte[] signature) throws IOException {
        byte[] chunk = new byte[512];
        byte[] window = new byte[signature.length];
        int pos = 0;
        while (pos < 16384) {
            int n = in.read(chunk);
            if (n < 0) throw new EOFException();
            if (n == 0) throw new IOException("小屏连接中断");
            for (int i=0;i<n;i++) {
                window[pos++ % window.length] = chunk[i];
                if (pos < window.length) continue;
                int k=0;
                while (k<window.length && window[(pos+k)%window.length] == signature[k]) k++;
                // Discard anything else in this read. An early ACK cannot confirm a future image.
                if (k==window.length) return;
            }
        }
        throw new IOException("小屏回执不匹配");
    }
    private static void discardStale(InputStream in) throws IOException {
        byte[] buf = new byte[512];
        int left = in.available();
        if (left > 16384) throw new IOException("蓝牙通道繁忙");
        while (left>0) {
            int count=in.read(buf,0,Math.min(left,buf.length));
            if (count<=0) throw new EOFException();
            left-=count;
        }
    }
    static void send(byte[] payload, InputStream in, OutputStream out, Deadline timeout)
            throws IOException, InterruptedException {
        timeout.arm(Stage.REQUEST,4000);
        discardStale(in);
        out.write(packet(payload,-1));
        out.flush();
        await(in,REQUEST);
        timeout.arm(Stage.IMAGE,5000);
        for (int p=0;p*256<payload.length;p++) {
            if (p!=0) Thread.sleep(15);
            if ((p+1)*256>=payload.length) discardStale(in);
            out.write(packet(payload,p));
            out.flush();
        }
        await(in,ACK);
    }
}
