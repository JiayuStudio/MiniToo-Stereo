package studio.jiayu.minitoo.stereopair;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;

public final class OutputTests {
    public static void main(String[] args) {
        String left = "02:00:00:" + "00:00:AB";
        String right = "02:00:00:" + "00:00:AC";
        assert OutputChoice.matches("provider:" + left.toLowerCase(java.util.Locale.ROOT), left);
        assert !OutputChoice.matches("provider:" + left, right);
        assert !OutputChoice.matches("provider:MiniToo", right);
        assert !OutputChoice.matches("provider:other" + right, right);
        assert !OutputChoice.matches("provider:" + right, null);
        assert !OutputChoice.matches(null, left);
        byte[] stereo = new byte[3528];
        byte[] mono = new byte[1764];
        ByteBuffer input = ByteBuffer.wrap(stereo).order(ByteOrder.LITTLE_ENDIAN);
        ByteBuffer output = ByteBuffer.wrap(mono).order(ByteOrder.LITTLE_ENDIAN);
        int[][] examples = {{32767,32767,32767}, {-32768,-32768,-32768}, {30000,-30000,0},
                {8192,0,4096}, {0,-8192,-4096}, {0,0,0}};
        for (int[] sample : examples) {
            input.clear();
            while (input.hasRemaining()) input.putShort((short)sample[0]).putShort((short)sample[1]);
            LocalPcm.mixMono(stereo, mono);
            output.rewind();
            while (output.hasRemaining()) {
                short value = output.getShort();
                assert value == sample[2] : value;
            }
        }
        System.out.println("PASS OutputTests: route identity and six stereo downmix cases");
    }
}
