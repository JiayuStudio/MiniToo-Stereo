package studio.jiayu.minitoo.stereopair;

import static studio.jiayu.minitoo.stereopair.PairViews.*;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.media.*;
import android.net.Uri;
import android.os.*;
import android.view.View;
import android.widget.*;
import java.io.IOException;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

/** Select a system music output independently from playing a local document. */
public final class LocalPair extends Activity {
    private static final int SELECT=10, MIC_REQUEST=11;
    private static final String NO_OUTPUT="请在蓝牙设置中连接 MiniToo 的媒体音频";
    private static final String MIC=android.Manifest.permission.RECORD_AUDIO;
    private TextView status,test,file,stop,retry,outputSwitch;
    private final TextView[] labels=new TextView[2];
    private final View[] icons=new View[2];
    private final String[] names={"左箱 L", "右箱 R"};
    private boolean canPlay,asked,visible;
    private volatile Thread worker;
    private AudioManager manager;
    private PairSelection pair;
    private int currentMask=-1;
    private OutputRouter router;
    private final AudioAttributes music=new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();
    private final Handler main=new Handler(Looper.getMainLooper());
    private Uri selected;
    private final AudioDeviceCallback monitor=new AudioDeviceCallback() {
        @Override public void onAudioDevicesAdded(AudioDeviceInfo[] devices){refresh();}
        @Override public void onAudioDevicesRemoved(AudioDeviceInfo[] devices){refresh();}
    };

    public static void open(Activity owner,String left,String right) {
        owner.startActivity(new Intent(owner,LocalPair.class).putExtra("left",left).putExtra("right",right));
    }
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        manager=getSystemService(AudioManager.class);
        pair=new PairSelection(getIntent().getStringExtra("left"),getIntent().getStringExtra("right"));
        PairViews ui=new PairViews(this);
        ScrollView root=new ScrollView(this);
        root.setBackgroundColor(PAGE);
        if(Build.VERSION.SDK_INT>=30)root.setOnApplyWindowInsetsListener((v,w)->{
            android.graphics.Insets i=w.getInsets(android.view.WindowInsets.Type.systemBars()|android.view.WindowInsets.Type.displayCutout());
            v.setPadding(i.left,i.top,i.right,i.bottom);return w;
        });
        LinearLayout page=ui.row(true);
        int pad=ui.dp(20);page.setPadding(pad,pad,pad,pad);root.addView(page);
        ui.add(page,ui.text("本机播放",25,INK,true),0);
        LinearLayout row=ui.row(false);
        for(int side=0;side<2;side++) {
            icons[side]=new Glyph(this,side);
            row.addView(icons[side],ui.dp(60),ui.dp(60));
            labels[side]=ui.text(names[side],16,side==0?BLUE:ORANGE,true);
            ui.flex(row,labels[side]);
        }
        ui.add(page,row,18);
        status=ui.text("",16,INK,false);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        status.setPadding(pad,pad,pad,pad);status.setBackground(ui.bg(CARD,16));ui.add(page,status,18);
        outputSwitch=ui.action("切换系统输出",BLUE,CARD,v->{
            if (router!=null && router.switchOutput()) return;
            if (Build.VERSION.SDK_INT>=34 && MediaRouter2.getInstance(this).showSystemOutputSwitcher())return;
            settings();
        });
        ui.add(page,outputSwitch,10);
        file=ui.action("选择音频文件",CARD,BLUE,v->{
            try{startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*"),SELECT);}
            catch(RuntimeException e){status.setText("未找到系统文件选择器");}
        });
        test=ui.action("试听",BLUE,CARD,v->play(null,false));
        stop=ui.action("停止",WARN,CARD,v->halt());
        retry=ui.action("检查输出",BLUE,CARD,v->play(null,true));
        ui.add(page,file,18);ui.add(page,test,10);ui.add(page,stop,10);ui.add(page,retry,10);
        ui.add(page,ui.action("蓝牙设置",BLUE,CARD,v->settings()),10);
        ui.add(page,ui.text("播放文件时请停留在本页。双箱校时可用麦克风测量延迟。",14,SOFT,false),12);
        ui.add(page,ui.action("返回配对",BLUE,CARD,v->finish()),10);
        asked=saved!=null&&saved.getBoolean("asked");
        setContentView(root);
    }
    private void settings() {
        halt();
        try{startActivity(new Intent(android.provider.Settings.ACTION_BLUETOOTH_SETTINGS));}
        catch(RuntimeException e){status.setText("请在系统设置中检查蓝牙");}
    }
    @Override protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);state.putBoolean("asked",asked);
    }
    @Override protected void onActivityResult(int code,int result,Intent data) {
        super.onActivityResult(code,result,data);
        if(code==SELECT && result==RESULT_OK && data!=null)selected=data.getData();
    }
    @Override protected void onStart() {
        super.onStart();
        visible=true;
        currentMask=-1;
        manager.registerAudioDeviceCallback(monitor,main);
        if(Build.VERSION.SDK_INT>=35) {
            try {router=new OutputRouter();}
            catch(SecurityException | IllegalStateException unavailable){router=null;}
        }
        refresh();
    }
    @Override protected void onResume() {
        super.onResume();
        if(selected!=null) {
            Uri uri=selected;
            selected=null;
            play(uri,false);
        }
    }
    @Override protected void onStop() {
        visible=false;
        manager.unregisterAudioDeviceCallback(monitor);
        if(router!=null){router.close();router=null;}
        halt();super.onStop();
    }
    private void refresh() {
        if(!visible)return;
        int mask=0;
        for(AudioDeviceInfo d:manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
            if(d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)continue;
            int side=pair.sideOf(PairSelection.canonical(d.getAddress()));
            if(side>=0)mask|=1<<side;
        }
        boolean changed=mask!=currentMask;
        currentMask=mask;
        for(int side=0;side<2;side++) {
            boolean active=(mask & (1<<side))!=0;
            icons[side].setAlpha(active?1f:.32f);
            labels[side].setTextColor(active?(side==0?BLUE:ORANGE):SOFT);
            labels[side].setContentDescription(names[side]+(active?"，可用":"，未选中"));
        }
        if(router!=null && router.pending>=0) {
            if(!router.confirmed())return;
            router.clear();
            changed=true;
        }
        if(changed) {
            canPlay=mask!=0;
            if(worker==null)status.setText(description());
        }
        busy(worker!=null);
    }
    private String description() {
        if(currentMask==0)return NO_OUTPUT;
        if(currentMask==3)return "检测到两路输出，播放前将检查实际声道";
        return "当前输出为"+names[currentMask-1]+"，左右声道合并播放";
    }
    private void busy(boolean value) {
        test.setText(currentMask==3?"试听左、右声道":"单箱试听");
        test.setEnabled(!value&&canPlay);file.setEnabled(!value&&canPlay);retry.setEnabled(!value);
        stop.setVisibility(value?View.VISIBLE:View.GONE);
        int other=router==null?-1:router.otherSide();
        outputSwitch.setText(other<0?"切换系统输出":"切换系统输出到"+names[other]);
        outputSwitch.setVisibility(currentMask==3 || (other<0 && Build.VERSION.SDK_INT<34)?View.GONE:View.VISIBLE);
        outputSwitch.setEnabled(!value);
        if(value)getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        else getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }
    /** API 35 added the public transferable route list. Transfer changes the system music destination. */
    private final class OutputRouter implements AutoCloseable {
        private final MediaRouter2 media=MediaRouter2.getInstance(LocalPair.this);
        private int pending=-1;
        private final MediaRouter2.RouteCallback routes=new MediaRouter2.RouteCallback(){
            @Override public void onRoutesUpdated(List<MediaRoute2Info> routes){refresh();}
        };
        private final MediaRouter2.TransferCallback transfers=new MediaRouter2.TransferCallback(){
            @Override public void onTransferFailure(MediaRoute2Info requested){
                if(pending>=0 && OutputChoice.matches(requested.getId(),pair.get(pending)))failed();
            }
        };
        private final Runnable verify=new Runnable(){
            @Override public void run(){
                if(router!=OutputRouter.this || pending<0)return;
                refresh();
                if(pending>=0)main.postDelayed(this,100);
            }
        };
        private final Runnable timeout=this::failed;
        OutputRouter(){
            media.registerRouteCallback(getMainExecutor(),routes,new RouteDiscoveryPreference.Builder(
                    Collections.singletonList(MediaRoute2Info.FEATURE_LIVE_AUDIO),false).build());
            media.registerTransferCallback(getMainExecutor(),transfers);
        }
        private MediaRoute2Info find(List<MediaRoute2Info> list,int side) {
            for(MediaRoute2Info route:list) {
                if(route.isSystemRoute() && route.getType()==MediaRoute2Info.TYPE_BLUETOOTH_A2DP &&
                        OutputChoice.matches(route.getId(),pair.get(side)))return route;
            }
            return null;
        }
        int otherSide() {
            if(currentMask!=1 && currentMask!=2)return -1;
            int side=2-currentMask;
            MediaRouter2.RoutingController controller=media.getSystemController();
            if(controller.getSelectedRoutes().size()!=1 || find(controller.getSelectedRoutes(),1-side)==null)return -1;
            return find(controller.getTransferableRoutes(),side)==null?-1:side;
        }
        boolean switchOutput() {
            int side=otherSide();
            if(side<0)return false;
            MediaRoute2Info route=find(media.getSystemController().getTransferableRoutes(),side);
            if(route==null)return false;
            pending=side;
            status.setText("正在切换到"+names[side]+"…");
            for(TextView button:new TextView[]{test,file,retry,outputSwitch})button.setEnabled(false);
            main.postDelayed(timeout,4500);
            main.postDelayed(verify,100);
            try {media.transferTo(route);}
            catch(SecurityException | IllegalStateException e){failed();}
            return true;
        }
        boolean confirmed(){
            List<MediaRoute2Info> selected=media.getSystemController().getSelectedRoutes();
            return currentMask==(1<<pending) && selected.size()==1 && find(selected,pending)!=null;
        }
        void failed(){
            if(pending<0)return;
            clear();refresh();
            status.setText("切换未确认，请检查系统输出。\n"+description());
        }
        void clear(){pending=-1;main.removeCallbacks(verify);main.removeCallbacks(timeout);}
        public void close(){
            clear();media.unregisterTransferCallback(transfers);media.unregisterRouteCallback(routes);
        }
    }
    private void halt(){Thread t=worker;if(t!=null)t.interrupt();}
    private void note(String value) {
        Thread t=Thread.currentThread();
        main.post(()->{if(worker==t&&!isDestroyed())status.setText(value);});
    }
    private void play(Uri uri, boolean probe) {
        if(worker!=null)return;
        status.setText("正在检查蓝牙输出…");busy(true);
        final boolean mic=checkSelfPermission(MIC)==PackageManager.PERMISSION_GRANTED;
        worker=new Thread(()->{
            Thread t=Thread.currentThread();
            AudioFocusRequest focus=new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(music)
                    .setOnAudioFocusChangeListener(change->{if(change<0)t.interrupt();},main).build();
            boolean granted=false;
            Stream stream=new Stream();
            String outcome;
            try {
                stream.resolve();
                if(!probe) {
                    granted=manager.requestAudioFocus(focus)==AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
                    if(!granted)throw new IOException("音频正被占用，请稍后重试");
                }
                if(probe) {
                    stream.warmup();
                    outcome=stream.mono?stream.report:"已确认两路独立输出";
                }else {
                    LocalPcm.Sink sink=data->{
                        if(!stream.live) {
                            stream.warmup();
                            if(mic && !stream.mono)stream.calibrate();
                            note(stream.mono?stream.report:(uri==null?"先左后右 · 低音量试听":"双箱播放中")+"\n"+stream.report);
                        }
                        stream.send(data);
                    };
                    if(uri!=null)LocalFile.stream(this,uri,sink);
                    else for(int n=0;n<LocalPcm.TEST_FRAMES;n++)sink.send(LocalPcm.testTone(n));
                    if(!stream.live)throw new IOException("音轨没有可播放的数据");
                    for(int n=0;n<19;n++)stream.send(stream.quiet);
                    outcome="播放结束\n"+stream.report;
                }
            }catch(IOException e){outcome=e.getMessage();}
            catch(RuntimeException e){outcome="系统未能打开蓝牙输出";}
            finally {
                stream.close();
                if(granted)manager.abandonAudioFocusRequest(focus);
            }
            final String result=t.isInterrupted()?"已停止":outcome;
            main.post(()->{
                if(worker!=t)return;
                worker=null;
                if(!visible || isDestroyed() || isFinishing())return;
                canPlay=currentMask>0;
                busy(false);status.setText(result);
                if(stream.live && !stream.invalid && !stream.mono && !mic && !asked && !t.isInterrupted() && hasWindowFocus()) {
                    asked=true;requestPermissions(new String[]{MIC},MIC_REQUEST);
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
        boolean mono;
        MonoSpeakerPlayer monoPlayer;
        PairClock clock=new PairClock();
        final StereoDelay delay=new StereoDelay();
        int offset,frames,underruns,acoustic;
        boolean live,invalid;
        long fresh;
        String report="按系统时间戳对齐 · 未实测出声差";
        void resolve()throws IOException {
            String l=getIntent().getStringExtra("left"),r=getIntent().getStringExtra("right");
            for(AudioDeviceInfo d:manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
                if(d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)continue;
                if(l!=null && d.getAddress().equalsIgnoreCase(l))outputs[0]=d;
                if(r!=null && d.getAddress().equalsIgnoreCase(r))outputs[1]=d;
            }
            if(outputs[0]!=null && outputs[1]!=null && outputs[0].getId()!=outputs[1].getId()) {
                mono=false;monoPlayer=null;
            }else if(outputs[0]!=null || outputs[1]!=null) {
                mono=true;
                int side=outputs[0]!=null?0:1;
                monoPlayer=new MonoSpeakerPlayer(outputs[side],side==0?"左箱 L":"右箱 R");
                report="单箱播放 · "+monoPlayer.label()+" · 双声道合并";
            }else throw new IOException(NO_OUTPUT);
        }
        boolean routed() {
            if(mono)return monoPlayer.routed();
            for(int i=0;i<2;i++) {
                AudioDeviceInfo d;
                if(Build.VERSION.SDK_INT>=36) {
                    List<AudioDeviceInfo> devices=tracks[i].getRoutedDevices();
                    if(devices.size()!=1)return false;
                    d=devices.get(0);
                }else d=tracks[i].getRoutedDevice();
                if(d==null || outputs[i]==null || d.getId()!=outputs[i].getId() ||
                        d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                        !outputs[i].getAddress().equalsIgnoreCase(d.getAddress()))return false;
            }
            return true;
        }
        void write(int i,byte[] data,int bytes)throws IOException {
            int wrote=0;long deadline=System.nanoTime()+900_000_000L;
            while(wrote<bytes) {
                if(Thread.currentThread().isInterrupted())throw new IOException("已停止");
                if(live && !routed())throw fail("蓝牙输出发生变化，已停止");
                int n=tracks[i].write(data,wrote,bytes-wrote,AudioTrack.WRITE_NON_BLOCKING);
                if(n<0 || System.nanoTime()>deadline)throw fail("蓝牙输出中断，已停止");
                wrote+=n;
                if(n==0)SystemClock.sleep(2);
            }
        }
        boolean measure() {
            if(mono || !tracks[0].getTimestamp(stamps[0]) || !tracks[1].getTimestamp(stamps[1]))return false;
            return clock.add(stamps[0].framePosition,stamps[0].nanoTime,
                    stamps[1].framePosition,stamps[1].nanoTime,System.nanoTime());
        }
        void warmup()throws IOException {
            if(mono) {
                monoPlayer.open();live=true;fresh=System.nanoTime();return;
            }
            int min=AudioTrack.getMinBufferSize(44100,AudioFormat.CHANNEL_OUT_STEREO,AudioFormat.ENCODING_PCM_16BIT);
            if(min<=0)throw new IOException(NO_OUTPUT);
            for(int i=0;i<2;i++) {
                tracks[i]=new AudioTrack.Builder().setAudioAttributes(music)
                        .setAudioFormat(new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(44100).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                        .setBufferSizeInBytes(Math.max(min,3528*7))
                        .setTransferMode(AudioTrack.MODE_STREAM).build();
                if(!tracks[i].setPreferredDevice(outputs[i]))throw new IOException(NO_OUTPUT);
                for(int n=0;n<5;n++)write(i,quiet,3528);
            }
            for(AudioTrack track:tracks)track.play();
            int stable=0;
            for(int n=0;n<85;n++) {
                write(0,quiet,3528);write(1,quiet,3528);
                if(routed()) {
                    stable++;
                    if(!measure())continue;
                    int delta=clock.estimate();
                    if(stable>=18 && delta!=Integer.MIN_VALUE) {
                        if(Math.abs(delta)>6615)throw new IOException("两路时间差超过 150 毫秒，已停止");
                        offset=delta;delay.reset(delta);
                        underruns=tracks[0].getUnderrunCount()+tracks[1].getUnderrunCount();
                        if(routed()){fresh=System.nanoTime();live=true;return;}
                        throw new IOException(NO_OUTPUT);
                    }
                }else {stable=0;clock=new PairClock();}
            }
            throw new IOException(stable>0?"未取得稳定的双路时钟，已停止":NO_OUTPUT);
        }
        IOException fail(String reason){invalid=true;return new IOException(reason);}
        void calibrate()throws IOException {
            note("正在测量两只音箱的实际出声差…");
            int error=AcousticCheck.measure(LocalPair.this,this::send);
            if(error==Integer.MIN_VALUE){report="校准声不清晰 · 仅按时间戳对齐";return;}
            if(Math.abs((long)offset+error)>6615)throw fail("两路延迟差过大，已停止");
            if(Math.abs(error)>44) {
                int previous=error;
                acoustic=error;delay.reset(offset+acoustic);
                note("已补偿，正在复测…");
                error=AcousticCheck.measure(LocalPair.this,this::send);
                if(error==Integer.MIN_VALUE || Math.abs(error)>=Math.abs(previous)) {
                    acoustic=0;delay.reset(offset);
                    throw fail("未能确认校正有效，已撤销补偿");
                }
            }
            if(Math.abs(error)>88)throw fail("复测仍差超过 2 毫秒，已停止");
            report=String.format(Locale.CHINA,"出声差实测 %.2f 毫秒",Math.abs(error)/44.1);
        }
        void send(byte[] frame)throws IOException {
            if(mono) {monoPlayer.send(frame);return;}
            if(!routed())throw fail("蓝牙输出发生变化，已停止");
            if(tracks[0].getUnderrunCount()+tracks[1].getUnderrunCount()!=underruns)
                throw fail("缓冲中断，已停止双路播放");
            if((frames++%5)==0 && measure()) {
                int estimate=clock.estimate();
                if(estimate!=Integer.MIN_VALUE) {
                    if(Math.abs(estimate-offset)>132 || Math.abs(estimate+acoustic)>6615)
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
        void close() {
            if(monoPlayer!=null) {monoPlayer.close();return;}
            for(AudioTrack track:tracks)if(track!=null) {
                try{track.pause();track.flush();}catch(RuntimeException ignored){}
                track.release();
            }
        }
    }
}
