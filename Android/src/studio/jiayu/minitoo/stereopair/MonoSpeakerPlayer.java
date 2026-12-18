package studio.jiayu.minitoo.stereopair;

import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioTrack;
import android.os.Build;
import android.os.SystemClock;
import java.io.IOException;
import java.util.List;

/** One verified A2DP output, used when the phone exposes only one music route. */
final class MonoSpeakerPlayer implements AutoCloseable {
    static final int RATE = 44100;
    static final int STEREO_BYTES = 3528;
    static final int MONO_BYTES = 1764;
    private final byte[] mono = new byte[MONO_BYTES];
    private final AudioDeviceInfo target;
    private final String label;
    private AudioTrack track;

    MonoSpeakerPlayer(AudioDeviceInfo target, String label) {
        if (target == null || target.getType() != AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
            throw new IllegalArgumentException("蓝牙音乐输出无效");
        this.target = target;
        this.label = label;
    }

    void open() throws IOException {
        int minimum = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT);
        if (minimum <= 0) throw new IOException("系统无法打开蓝牙单声道输出");
        track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(new AudioFormat.Builder()
                        .setSampleRate(RATE)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setBufferSizeInBytes(Math.max(minimum, MONO_BYTES * 7))
                .setTransferMode(AudioTrack.MODE_STREAM).build();
        if (track.getState() != AudioTrack.STATE_INITIALIZED || !track.setPreferredDevice(target)) {
            close();
            throw new IOException("系统没有开放所选音箱的音乐输出");
        }
        byte[] silence = new byte[MONO_BYTES];
        for (int i = 0; i < 5; i++) write(silence, false);
        track.play();
        for (int i = 0; i < 20; i++) {
            write(silence, false);
            if (routed()) return;
            SystemClock.sleep(20);
        }
        close();
        throw new IOException("蓝牙单声道输出没有进入所选音箱");
    }

    String label() { return label; }

    boolean routed() {
        if (track == null) return false;
        AudioDeviceInfo current;
        if (Build.VERSION.SDK_INT >= 36) {
            List<AudioDeviceInfo> devices = track.getRoutedDevices();
            if (devices.size() != 1) return false;
            current = devices.get(0);
        } else {
            current = track.getRoutedDevice();
        }
        return current != null && current.getId() == target.getId() &&
                current.getType() == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP;
    }

    void send(byte[] stereo) throws IOException {
        if (stereo == null || stereo.length != STEREO_BYTES)
            throw new IllegalArgumentException("音频帧格式无效");
        LocalPcm.mixMono(stereo, mono);
        write(mono, true);
    }

    private void write(byte[] data, boolean live) throws IOException {
        if (track == null) throw new IOException("蓝牙输出未启动");
        int written = 0;
        long deadline = System.nanoTime() + 900_000_000L;
        while (written < data.length) {
            if (Thread.currentThread().isInterrupted()) throw new IOException("已停止");
            if (live && !routed()) throw new IOException("蓝牙输出已变化，已停止");
            int count = track.write(data, written, data.length - written, AudioTrack.WRITE_NON_BLOCKING);
            if (count < 0 || System.nanoTime() > deadline) throw new IOException("蓝牙输出中断，已停止");
            written += count;
            if (count == 0) SystemClock.sleep(2);
        }
    }

    @Override public void close() {
        AudioTrack current = track;
        track = null;
        if (current == null) return;
        try { current.pause(); current.flush(); } catch (RuntimeException ignored) {}
        current.release();
    }
}
