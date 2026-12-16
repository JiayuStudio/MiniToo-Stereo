package studio.jiayu.minitoo.stereopair;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.*;
import java.io.IOException;
import java.util.Arrays;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;

/** The playback thread keeps feeding both tracks while this worker samples and correlates. */
final class AcousticCheck {
    static int measure(Context context, LocalPcm.Sink sink) throws IOException {
        if(context.checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED)
            return Acoustics.INVALID;
        AtomicBoolean ready=new AtomicBoolean();
        FutureTask<Integer> task=new FutureTask<>(()->capture(context,ready));
        Thread thread=new Thread(task,"MiniToo acoustic timing");
        long until=System.nanoTime()+6_500_000_000L;
        thread.start();
        try {
            int index=0, sent=0;
            byte[] silence=new byte[3528];
            while(!task.isDone()){
                if(Thread.currentThread().isInterrupted()) throw new IOException("已停止");
                if(System.nanoTime()>until || ++sent>330) return Acoustics.INVALID;
                sink.send(ready.get() && index<90?Acoustics.frame(index++):silence);
            }
            return task.get();
        } catch(ExecutionException|CancellationException e) {
            return Acoustics.INVALID;
        } catch(InterruptedException e) {
            Thread.currentThread().interrupt(); throw new IOException("已停止",e);
        } finally {
            task.cancel(true);
        }
    }
    private static boolean internal(AudioRecord r){
        AudioDeviceInfo d=r.getRoutedDevice();
        return d!=null && d.getType()==AudioDeviceInfo.TYPE_BUILTIN_MIC;
    }
    private static int capture(Context context,AtomicBoolean ready) throws InterruptedException {
        AudioManager manager=context.getSystemService(AudioManager.class);
        if(manager==null || manager.isMicrophoneMute()) return Acoustics.INVALID;
        AudioDeviceInfo builtIn=null;
        for(AudioDeviceInfo d:manager.getDevices(AudioManager.GET_DEVICES_INPUTS))
            if(d.getType()==AudioDeviceInfo.TYPE_BUILTIN_MIC) {builtIn=d; break;}
        if(builtIn==null) return Acoustics.INVALID;
        for(int rate:new int[]{48000,44100}){
            int size=AudioRecord.getMinBufferSize(rate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
            if(size<=0) continue;
            short[] samples=new short[rate*27/10];
            try {
                AudioRecord mic=null;
                try {
                    if(Thread.currentThread().isInterrupted()) return Acoustics.INVALID;
                    mic=new AudioRecord(MediaRecorder.AudioSource.UNPROCESSED,rate,
                        AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT,Math.max(size,rate));
                    if(mic.getState()!=AudioRecord.STATE_INITIALIZED || !mic.setPreferredDevice(builtIn)) continue;
                    if(Thread.currentThread().isInterrupted()) return Acoustics.INVALID;
                    mic.startRecording();
                    if(mic.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING || !internal(mic)) return Acoustics.INVALID;
                    long until=System.nanoTime()+3_100_000_000L;
                    if(Thread.currentThread().isInterrupted()) return Acoustics.INVALID;
                    ready.set(true);
                    for(int n=0;n<samples.length;){
                        if(Thread.currentThread().isInterrupted() || System.nanoTime()>until || !internal(mic))
                            return Acoustics.INVALID;
                        int read=mic.read(samples,n,samples.length-n,AudioRecord.READ_NON_BLOCKING);
                        if(read<0) return Acoustics.INVALID;
                        n+=read;
                        if(read==0) Thread.sleep(8);
                    }
                    if(!internal(mic) || manager.isMicrophoneMute() || Thread.currentThread().isInterrupted())
                        return Acoustics.INVALID;
                } finally {
                    if(mic!=null) mic.release();
                }
                return Acoustics.measure(samples,rate);
            } finally {
                Arrays.fill(samples,(short)0);
            }
        }
        return Acoustics.INVALID;
    }
}
