package studio.jiayu.minitoo.stereopair;

import static studio.jiayu.minitoo.stereopair.PairViews.*;
import android.app.Activity;
import android.content.Intent;
import android.media.*;
import android.net.Uri;
import android.os.*;
import android.view.View;
import android.widget.*;
import java.io.IOException;
import java.util.List;

/** Direct playback needs two independently routed music tracks. Silence is the only probe. */
public final class LocalPair extends Activity {
    private static final int SELECT=10;
    private static final String UNAVAILABLE="当前没有两路独立蓝牙输出。请检查两只音箱的媒体音频连接。";
    private static final String MIC=android.Manifest.permission.RECORD_AUDIO;
    private TextView status, test, file, stop, retry;
    private boolean canPlay,asked;
    private volatile Thread worker;
    private AudioManager manager;
    private final AudioAttributes music=new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();
    private final Handler main=new Handler(Looper.getMainLooper());
    private Uri selected;

    public static void open(Activity owner, String left, String right) {
        owner.startActivity(new Intent(owner, LocalPair.class).putExtra("left",left).putExtra("right",right));
    }
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        manager=getSystemService(AudioManager.class);
        PairViews ui=new PairViews(this);
        ScrollView root=new ScrollView(this);
        root.setBackgroundColor(PAGE);
        if(Build.VERSION.SDK_INT>=30) root.setOnApplyWindowInsetsListener((v,w)->{
            android.graphics.Insets i=w.getInsets(android.view.WindowInsets.Type.systemBars()|android.view.WindowInsets.Type.displayCutout());
            v.setPadding(i.left,i.top,i.right,i.bottom);return w;
        });
        LinearLayout page=ui.row(true);
        int pad=ui.dp(20); page.setPadding(pad,pad,pad,pad); root.addView(page);
        ui.add(page,ui.text("本机双箱播放",25,INK,true),0);
        LinearLayout row=ui.row(false);
        for(int s=0;s<2;s++) {
            row.addView(new Glyph(this,s),ui.dp(72),ui.dp(72));
            ui.flex(row,ui.text(s==0?"左声道":"右声道",16,s==0?BLUE:ORANGE,true));
        }
        ui.add(page,row,18);
        status=ui.text("",16,INK,false);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        status.setPadding(pad,pad,pad,pad); status.setBackground(ui.bg(CARD,16)); ui.add(page,status,18);
        file=ui.action("选择音频文件",CARD,BLUE,v->{
            try { startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*"),SELECT); }
            catch(RuntimeException e){status.setText("未找到系统文件选择器");}
        });
        test=ui.action("试听左、右声道",BLUE,CARD,v->play(null,false));
        stop=ui.action("停止",WARN,CARD,v->halt());
        retry=ui.action("重新检查双路输出",BLUE,CARD,v->play(null,true));
        ui.add(page,file,18); ui.add(page,test,10); ui.add(page,stop,10);
        ui.add(page,retry,10);
        ui.add(page,ui.action("蓝牙设置",BLUE,CARD,v->{
            halt();
            try{startActivity(new Intent(android.provider.Settings.ACTION_BLUETOOTH_SETTINGS));}
            catch(RuntimeException e){status.setText("请在系统设置中检查蓝牙");}
        }),10);
        ui.add(page,ui.text("播放时请停留在本页。允许麦克风后，播放前用几声短音测量左右延迟，录音不会保存。",14,SOFT,false),16);
        ui.add(page,ui.action("返回配对",BLUE,CARD,v->finish()),10);
        asked=saved!=null&&saved.getBoolean("asked");
        setContentView(root); busy(false);
    }
    @Override protected void onSaveInstanceState(Bundle state){
        super.onSaveInstanceState(state);state.putBoolean("asked",asked);
    }
    @Override protected void onActivityResult(int code,int result,Intent data){
        super.onActivityResult(code,result,data);
        if(code==SELECT && result==RESULT_OK && data!=null)selected=data.getData();
    }
    @Override protected void onResume(){
        super.onResume();
        if(worker==null) play(selected,selected==null);
        selected=null;
    }
    @Override protected void onStop(){halt();super.onStop();}
    private void busy(boolean value){
        test.setEnabled(!value&&canPlay);file.setEnabled(!value&&canPlay);retry.setEnabled(!value);
        stop.setVisibility(value?View.VISIBLE:View.GONE);
        if(value)getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        else getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }
    private void halt(){Thread t=worker;if(t!=null)t.interrupt();}
    private void note(String value){
        Thread t=Thread.currentThread();
        main.post(()->{if(worker==t&&!isDestroyed())status.setText(value);});
    }
    private void play(Uri uri,boolean probe){
        if(worker!=null)return;
        status.setText("正在检查两路蓝牙输出…"); busy(true);
        final boolean mic=checkSelfPermission(MIC)==android.content.pm.PackageManager.PERMISSION_GRANTED;
        worker=new Thread(()->{
            Thread t=Thread.currentThread();
            AudioFocusRequest focus=new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(music).setOnAudioFocusChangeListener(change->{if(change<0)t.interrupt();},main).build();
            boolean granted=false;
            Stream pair=new Stream();
            String outcome;
            try{
                pair.resolve();
                if(!(granted=manager.requestAudioFocus(focus)==AudioManager.AUDIOFOCUS_REQUEST_GRANTED))
                    throw new IOException("音频正被占用，请稍后重试");
                if(probe)pair.warmup();
                if(!probe){
                    LocalPcm.Sink sink=data->{
                        if(!pair.live){
                            pair.warmup();
                            if(mic)pair.calibrate();
                            note((uri==null?"先左后右 · 低音量试听":"本机播放中 · 左右独立输出")+"\n"+pair.report);
                        }
                        pair.send(data);
                    };
                    if(uri!=null)LocalFile.stream(this,uri,sink);
                    else for(int n=0;n<LocalPcm.TEST_FRAMES;n++) sink.send(LocalPcm.testTone(n));
                    if(!pair.live)throw new IOException("音轨没有可播放的数据");
                    for(int n=0;n<19;n++)pair.send(pair.quiet);
                }
                outcome=probe?"两路独立输出已确认，可以播放。":"播放结束\n"+pair.report;
            }catch(IOException e){outcome=e.getMessage();}
            catch(RuntimeException e){outcome="系统未能打开两路蓝牙输出";}
            finally{
                pair.close();
                if(granted)manager.abandonAudioFocusRequest(focus);
            }
            final String result=t.isInterrupted()?"已停止":outcome;
            main.post(()->{
                if(worker!=t)return;
                worker=null;
                if(isDestroyed()||isFinishing())return;
                canPlay=pair.live&&!pair.invalid;
                busy(false);status.setText(result);
                if(probe&&canPlay&&!mic&&!asked&&!t.isInterrupted()&&hasWindowFocus()){
                    asked=true;
                    requestPermissions(new String[]{MIC},11);
                }
            });
        },"MiniToo stereo output");
        worker.start();
    }
    private final class Stream {
        final AudioTrack[] tracks=new AudioTrack[2];
        final AudioDeviceInfo[] outputs=new AudioDeviceInfo[2];
        final AudioTimestamp[] stamps={new AudioTimestamp(),new AudioTimestamp()};
        final byte[][] channels=new byte[2][3528];
        final byte[] quiet=new byte[3528];
        PairClock clock=new PairClock();
        final StereoDelay delay=new StereoDelay();
        int offset,frames,underruns,acoustic;
        boolean live,invalid;
        long fresh;
        String report="按系统时间戳对齐 · 未实测出声差";
        void resolve() throws IOException {
            String l=getIntent().getStringExtra("left"),r=getIntent().getStringExtra("right");
            for(AudioDeviceInfo d:manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)){
                if(d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)continue;
                if(d.getAddress().equalsIgnoreCase(l))outputs[0]=d;
                if(d.getAddress().equalsIgnoreCase(r))outputs[1]=d;
            }
            if(outputs[0]==null || outputs[1]==null || outputs[0].getId()==outputs[1].getId())
                throw new IOException(UNAVAILABLE);
        }
        boolean routed(){
            for(int i=0;i<2;i++){
                AudioDeviceInfo d;
                if(Build.VERSION.SDK_INT>=36){
                    List<AudioDeviceInfo> devices=tracks[i].getRoutedDevices();
                    if(devices.size()!=1)return false;
                    d=devices.get(0);
                }else d=tracks[i].getRoutedDevice();
                if(d==null||d.getId()!=outputs[i].getId()||d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)return false;
            }
            return true;
        }
        void write(int i,byte[] data,int bytes)throws IOException {
            int wrote=0; long deadline=System.nanoTime()+900_000_000L;
            while(wrote<bytes){
                if(Thread.currentThread().isInterrupted())throw new IOException("已停止");
                if(live && !routed())throw fail("蓝牙输出发生变化，已停止");
                int n=tracks[i].write(data,wrote,bytes-wrote,AudioTrack.WRITE_NON_BLOCKING);
                if(n<0 || System.nanoTime()>deadline)throw fail("蓝牙输出中断，已停止");
                wrote+=n;
                if(n==0)SystemClock.sleep(2);
            }
        }
        boolean measure(){
            if(!tracks[0].getTimestamp(stamps[0])||!tracks[1].getTimestamp(stamps[1]))return false;
            return clock.add(stamps[0].framePosition,stamps[0].nanoTime,stamps[1].framePosition,stamps[1].nanoTime,System.nanoTime());
        }
        void warmup() throws IOException {
            int min=AudioTrack.getMinBufferSize(44100,AudioFormat.CHANNEL_OUT_STEREO,AudioFormat.ENCODING_PCM_16BIT);
            if(min<=0)throw new IOException(UNAVAILABLE);
            for(int i=0;i<2;i++){
                tracks[i]=new AudioTrack.Builder().setAudioAttributes(music)
                  .setAudioFormat(new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(44100).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                  .setBufferSizeInBytes(Math.max(min,3528*7)).setTransferMode(AudioTrack.MODE_STREAM).build();
                if(!tracks[i].setPreferredDevice(outputs[i])) throw new IOException(UNAVAILABLE);
                for(int n=0;n<5;n++)write(i,quiet,3528);
            }
            for(AudioTrack t:tracks)t.play();
            int stable=0;
            for(int n=0;n<85;n++){
                write(0,quiet,3528);write(1,quiet,3528);
                if(routed()){
                    stable++;
                    if(!measure())continue;
                    int delta=clock.estimate();
                    if(stable>=18 && delta!=Integer.MIN_VALUE){
                        if(Math.abs(delta)>6615)throw new IOException("两路时间差超过 150 毫秒，已停止");
                        offset=delta;
                        delay.reset(delta);
                        underruns=tracks[0].getUnderrunCount()+tracks[1].getUnderrunCount();
                        if(routed()){fresh=System.nanoTime();live=true;return;}
                        throw new IOException(UNAVAILABLE);
                    }
                }else{stable=0;clock=new PairClock();}
            }
            throw new IOException(stable>0?"未取得稳定的双路时钟，已停止":UNAVAILABLE);
        }
        IOException fail(String reason){invalid=true;return new IOException(reason);}
        void calibrate() throws IOException{
            note("正在测量两只音箱的实际出声差…");
            int error=AcousticCheck.measure(LocalPair.this,this::send);
            if(error==Integer.MIN_VALUE){report="校准声不清晰 · 仅按时间戳对齐";return;}
            if(Math.abs((long)offset+error)>6615)throw fail("两路延迟差过大，已停止");
            if(Math.abs(error)>44){
                int previous=error;
                acoustic=error;delay.reset(offset+acoustic);
                note("已补偿，正在复测…");
                error=AcousticCheck.measure(LocalPair.this,this::send);
                if(error==Integer.MIN_VALUE || Math.abs(error)>=Math.abs(previous)){
                    acoustic=0;delay.reset(offset);
                    throw fail("未能确认校正有效，已撤销补偿");
                }
            }
            if(Math.abs(error)>88)throw fail("复测仍差超过 2 毫秒，已停止");
            report=String.format(java.util.Locale.CHINA,"出声差实测 %.2f 毫秒",Math.abs(error)/44.1);
        }
        void send(byte[] frame)throws IOException{
            if(!routed())throw fail("蓝牙输出发生变化，已停止");
            if(tracks[0].getUnderrunCount()+tracks[1].getUnderrunCount()!=underruns)
                throw fail("缓冲中断，已停止双路播放");
            if((frames++%5)==0 && measure()){
                int estimate=clock.estimate();
                if(estimate!=Integer.MIN_VALUE){
                    if(Math.abs(estimate-offset)>132||Math.abs(estimate+acoustic)>6615)
                        throw fail("两路时钟已偏离，已停止");
                    fresh=System.nanoTime();
                    if(Math.abs(estimate-offset)>4)offset+=Integer.compare(estimate,offset);
                    delay.trim(offset+acoustic);
                }
            }
            if(System.nanoTime()-fresh>1_400_000_000L)throw fail("双路时钟已失效，已停止");
            delay.process(frame,channels);
            write(0,channels[0],3528);write(1,channels[1],3528);
        }
        void close(){
            for(AudioTrack t:tracks)if(t!=null){
                try{t.pause();t.flush();}catch(RuntimeException ignored){}
                t.release();
            }
        }
    }
}
