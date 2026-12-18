package studio.jiayu.minitoo.stereopair;

import java.io.IOException;
import java.util.Arrays;

/** Small streaming PCM utilities. No Android dependency, no file or microphone access. */
public final class LocalPcm {
    private LocalPcm() {}
    public static final int TEST_FRAMES = 150;
    private static final int RATE = 44100;
    private static void put16(byte[] buffer, int offset, int value) {
        buffer[offset] = (byte) value;
        buffer[offset + 1] = (byte) (value >> 8);
    }

    public static byte[] testTone(int index) {
        if (index < 0 || index >= TEST_FRAMES) throw new IllegalArgumentException();
        byte[] frame = new byte[3528];
        int side = index < 75 ? 0 : 1;
        for (int n = 0; n < 882; n++) {
            double t = ((index % 75) * 882 + n) / (double) RATE - .20;
            if (t < 0 || t >= 1.05) continue;
            double env = Math.min(1, t * 80) * Math.exp(-3.3 * t) * Math.min(1, (1.05 - t) * 20);
            double phase = 2 * Math.PI * (side == 0 ? 440 : 554.365) * t;
            int sample = (int) Math.round(980 * env * (.8 * Math.sin(phase) + .2 * Math.sin(2 * phase)));
            put16(frame, 4 * n + 2 * side, sample);
        }
        return frame;
    }

    interface Sink { void send(byte[] frame) throws IOException; }

    static void mixMono(byte[] stereo, byte[] mono) {
        if (stereo == null || stereo.length != 3528 || mono == null || mono.length != 1764)
            throw new IllegalArgumentException("单声道混合格式无效");
        for (int frame = 0; frame < 882; frame++) {
            int at = frame * 4;
            int left = (short) ((stereo[at] & 255) | (stereo[at + 1] << 8));
            int right = (short) ((stereo[at + 2] & 255) | (stereo[at + 3] << 8));
            int sample = Math.round((left + right) / 2.0f);
            mono[frame * 2] = (byte) sample;
            mono[frame * 2 + 1] = (byte) (sample >> 8);
        }
    }

    /** Retains fractional phase across decoder buffers. Output is always 44.1 kHz interleaved stereo. */
    static final class Converter {
        private final int rate;
        private final Sink sink;
        private final byte[] frame = new byte[3528];
        private int previousL, previousR, step, used;
        private boolean first = true;
        Converter(int sourceRate, Sink output) {
            if (sourceRate < 8000 || sourceRate > 384000) throw new IllegalArgumentException("采样率不支持");
            rate = sourceRate;
            sink = output;
        }
        void sample(int l, int r) throws IOException {
            if (first) {
                first = false;
                emit(l, r);
                step = rate;
            } else {
                while (step <= RATE) {
                    emit(previousL + (int) (((long) (l - previousL) * step) / RATE),
                         previousR + (int) (((long) (r - previousR) * step) / RATE));
                    step += rate;
                }
                step -= RATE;
            }
            previousL = l;
            previousR = r;
        }
        private void emit(int l, int r) throws IOException {
            put16(frame, used, l);
            put16(frame, used + 2, r);
            used += 4;
            if (used == frame.length) {
                sink.send(frame);
                used = 0;
            }
        }
        void finish() throws IOException {
            while (!first && step < RATE) {
                emit(previousL, previousR);
                step += rate;
            }
            if (used != 0) {
                Arrays.fill(frame, used, frame.length, (byte) 0);
                sink.send(frame);
                used = 0;
            }
        }
    }
}
