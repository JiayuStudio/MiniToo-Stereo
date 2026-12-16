package studio.jiayu.minitoo.stereopair;

import java.util.Arrays;

/** Pure Java regression tests. No Android framework, devices or audio streams. */
public final class PairClockTests {
    private static final long MS = 1_000_000L;
    private static final long TIME = 50_000 * MS;
    private static final int UNKNOWN = Integer.MIN_VALUE;
    private static int checks;

    private static void check(boolean condition, String name) {
        if (!condition) throw new AssertionError(name);
        checks++;
    }

    private static void put16(byte[] data, int index, int sample) {
        data[index] = (byte) sample;
        data[index + 1] = (byte) (sample >>> 8);
    }

    private static int get16(byte[] data, int index) {
        return (short) ((data[index] & 255) | (data[index + 1] << 8));
    }

    private static void split() {
        int[] edge = {0, 1, -1, 32767, -32768, 0x1234, -0x4321, 0};
        byte[] src = new byte[882 * 4], left = new byte[src.length], right = new byte[src.length];
        Arrays.fill(left, (byte) 0x11);
        Arrays.fill(right, (byte) 0x22);
        for (int i = 0; i < 882; i++) {
            int l = i < edge.length ? edge[i] : (short) (i * 301);
            int r = i < edge.length ? edge[(i + 3) % edge.length] : (short) (i * -103);
            put16(src, i * 4, l);
            put16(src, i * 4 + 2, r);
        }
        byte[] original = src.clone();
        PairClock.split(src, left, right);
        check(Arrays.equals(original, src), "source was modified");
        for (int p = 0; p < src.length; p += 4) {
            int l = get16(src, p), r = get16(src, p + 2);
            check(get16(left, p) == l && get16(left, p + 2) == l, "left not dual mono");
            check(get16(right, p) == r && get16(right, p + 2) == r, "right not dual mono");
        }
        Arrays.fill(src, (byte) 0);
        PairClock.split(src, left, right);
        check(Arrays.equals(left, src) && Arrays.equals(right, src), "old audio after silence");
    }

    // Both positions advance 4410 frames per observation, independent of sampling order.
    private static void signed(int raw, long rightMinusLeftNs, int expected) {
        PairClock clock = new PairClock();
        check(clock.estimate() == UNKNOWN, "new clock must be untrusted");
        for (int n = 0; n < 5; n++) {
            long now = TIME + n * 100 * MS, leftTime = now - 50 * MS;
            long base = 44_100L + n * 4_410L;
            check(clock.add(base + raw, leftTime, base, leftTime + rightMinusLeftNs, now), "valid stamp rejected");
            check(clock.estimate() == (n < 2 ? UNKNOWN : expected), "bad sign, timestamp normalization or warmup");
        }
    }

    private static boolean observe(PairClock clock, int n, int delta) {
        long now = TIME + n * 100 * MS, base = 44_100L + n * 4_410L;
        return clock.add(base + delta, now, base, now, now);
    }

    private static void invalid() {
        PairClock clock = new PairClock();
        check(!clock.add(1, 0, 1, TIME, TIME), "zero L timestamp");
        check(!clock.add(1, TIME, 1, 0, TIME), "zero R timestamp");
        check(!clock.add(1, TIME - 601 * MS, 1, TIME - 601 * MS, TIME), "stale pair");
        check(!clock.add(1, TIME + 601 * MS, 1, TIME + 601 * MS, TIME), "future pair");
        check(!observe(clock, 0, 8821) && !observe(clock, 0, -8821), "over 200 ms");
        check(clock.estimate() == UNKNOWN, "invalid stamps must not establish a skew");
        check(observe(clock, 0, 0), "first valid frame");
        check(!clock.add(44_100, TIME, 44_101, TIME, TIME), "duplicate L");
        check(!clock.add(44_101, TIME, 44_100, TIME, TIME), "duplicate R");
        check(!clock.add(44_099, TIME, 44_101, TIME, TIME), "L regressed");
        check(!clock.add(44_101, TIME, 44_099, TIME, TIME), "R regressed");
        check(clock.estimate() == UNKNOWN, "invalid frames must not count towards warmup");
    }

    private static void discontinuity() {
        PairClock clock = new PairClock();
        int[] delays = { -20, 24, 5, 11, -15 };
        for (int n = 0; n < delays.length; n++) check(observe(clock, n, delays[n]), "nearby readings");
        check(clock.estimate() == 5, "five-reading median");
        check(observe(clock, 5, 441), "ten ms jump accepted as a sample");
        check(clock.estimate() == UNKNOWN, "jump silently counted as stable");
        for (int n = 6; n <= 9; n++) {
            check(observe(clock, n, 441), "new stable position");
            check(clock.estimate() == (n < 9 ? UNKNOWN : 441), "window across clock jump");
        }
        for (int n = 10; n < 30; n++) {
            check(observe(clock, n, (n & 1) == 0 ? -441 : 441), "oscillating measurements");
            check(clock.estimate() == UNKNOWN, "unstable signs must not converge");
        }
        for (int n = 30; n < 35; n++) check(observe(clock, n, -441), "negative recovery");
        check(clock.estimate() == -441, "new stable negative skew");
    }

    public static void main(String[] args) {
        split();
        signed(0, 0, 0);
        signed(441, 0, 441);            // L ahead by 10 ms, insert silence on L.
        signed(-441, 0, -441);          // R ahead by 10 ms, insert silence on R.
        signed(0, 10 * MS, 441);        // Same frame reached later on R.
        signed(0, -10 * MS, -441);
        signed(-441, 10 * MS, 0);       // Different lookup times, actual clocks match.
        signed(441, -10 * MS, 0);
        signed(220, -10 * MS, -221);    // Timestamp correction reverses the raw sign.
        signed(-220, 10 * MS, 221);
        signed(0, 500_000L, 22);        // Sub-millisecond rounding.
        signed(0, -500_000L, -22);
        invalid();
        discontinuity();
        System.out.println("PASS PairClockTests (" + checks + " checks): PCM split, timestamp signs, outliers, jumps and recovery.");
    }
}
