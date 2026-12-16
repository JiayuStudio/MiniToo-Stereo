package studio.jiayu.minitoo.stereopair;

import static android.Manifest.permission.*;
import static android.bluetooth.BluetoothDevice.*;
import static studio.jiayu.minitoo.stereopair.PairViews.*;

import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.Insets;
import android.location.LocationManager;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Screen assignment and Android pairing. This screen does not redirect audio. */
@SuppressWarnings("deprecation") // Android 10–12 parcel access and system permission flows
public final class MainActivity extends Activity {
    private static final int ACCESS=51, ENABLE=52;
    private static final String[] LABEL={"L","R"};
    private final Handler main=new Handler(Looper.getMainLooper());
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private final Map<String,BluetoothDevice> nearby=new LinkedHashMap<>(), known=new LinkedHashMap<>();
    private final Set<String> bonded=new HashSet<>();
    private final TextView[] sides=new TextView[2], result=new TextView[2];
    private final LinearLayout[] cells=new LinearLayout[2];
    private final String[] report=new String[2];
    private final boolean[] confirmed=new boolean[2];
    private PairViews ui;
    private TextView state, scan, local, write, settings;
    private TextView outputReport;
    private AudioManager audio;
    private final AudioDeviceCallback monitor=new AudioDeviceCallback(){
        @Override public void onAudioDevicesAdded(AudioDeviceInfo[] devices){reportOutputs();}
        @Override public void onAudioDevicesRemoved(AudioDeviceInfo[] devices){reportOutputs();}
    };
    private LinearLayout list;
    private View swap;
    private PairSelection pick;
    private BluetoothAdapter bt;
    private PanelWriter writer;
    private boolean registered, scanning, ready, blocked, prompted, pendingWrite, foreground;
    private String bonding, notice;
    private SharedPreferences prefs;
    private final Runnable bondTimeout=()->finishBond(true);
    private final Runnable scanTimeout=()->{ stopScan(); refresh(); };

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        ui=new PairViews(this);
        audio=getSystemService(AudioManager.class);
        prefs=getSharedPreferences("pair",MODE_PRIVATE);
        pick=new PairSelection(prefs.getString("left",null),prefs.getString("right",null));
        BluetoothManager m=getSystemService(BluetoothManager.class);
        if(m!=null) bt=m.getAdapter();
        if(saved!=null) {
            prompted=saved.getBoolean("prompted");
            blocked=saved.getBoolean("blocked");
            bonding=saved.getString("bonding");
            pendingWrite=saved.getBoolean("pendingWrite");
            if(bonding!=null) main.postDelayed(bondTimeout,45000);
            if(saved.getBoolean("interrupted")) notice="写入已中断，可重新写入";
        }
        layout();
        if(bt!=null) {
            IntentFilter f=new IntentFilter();
            f.addAction(ACTION_FOUND); f.addAction(ACTION_NAME_CHANGED);
            f.addAction(ACTION_BOND_STATE_CHANGED); f.addAction(BluetoothAdapter.ACTION_STATE_CHANGED);
            f.addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED);
            try {
                if(Build.VERSION.SDK_INT>=33) registerReceiver(receiver,f,Context.RECEIVER_EXPORTED);
                else registerReceiver(receiver,f);
                registered=true;
            } catch (RuntimeException e) { notice="请用系统蓝牙设置完成配对"; }
        }
    }
    private void layout() {
        ScrollView area=new ScrollView(this);
        area.setFillViewport(true);
        area.setId(android.R.id.list);
        if(Build.VERSION.SDK_INT>=30) {
            getWindow().setDecorFitsSystemWindows(false);
            area.setOnApplyWindowInsetsListener((v,w)->{
                Insets i=w.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());
                v.setPadding(i.left,i.top,i.right,i.bottom);
                return w;
            });
        }
        LinearLayout page=ui.row(true);
        int pad=ui.dp(19);
        page.setPadding(pad,ui.dp(22),pad,ui.dp(30));
        int width=getResources().getConfiguration().screenWidthDp>600?ui.dp(600):MATCH;
        area.addView(page,new FrameLayout.LayoutParams(width,WRAP,Gravity.CENTER_HORIZONTAL));
        TextView product=ui.text("MiniToo 双箱立体声",25,INK,true);
        product.setAccessibilityHeading(true);
        ui.add(page,product,0);
        LinearLayout title=ui.row(false);
        ui.flex(title,ui.text("手机蓝牙配对",19,INK,true));
        settings=ui.action("蓝牙设置",BLUE,PAGE,v->open(new Intent(Settings.ACTION_BLUETOOTH_SETTINGS)));
        title.addView(settings);
        ui.add(page,title,15);
        LinearLayout box=ui.row(true);
        box.setBackground(ui.bg(CARD,20));
        box.setPadding(ui.dp(10),ui.dp(12),ui.dp(10),ui.dp(12));
        LinearLayout pair=ui.row(false);
        for(int side=0;side<2;side++) {
            int s=side;
            LinearLayout cell=cells[s]=ui.row(true);
            cell.setGravity(Gravity.CENTER_HORIZONTAL);
            cell.setPadding(0,ui.dp(8),0,ui.dp(8));
            ui.touch(cell,CARD,12,v->choose(s));
            cell.addView(new Glyph(this,s),new LinearLayout.LayoutParams(MATCH,ui.dp(85)));
            sides[s]=ui.text("",15,s==0?BLUE:ORANGE,true);
            result[s]=ui.text("",13,SOFT,false);
            sides[s].setGravity(Gravity.CENTER);
            result[s].setGravity(Gravity.CENTER);
            result[s].setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
            ui.add(cell,sides[s],8);
            ui.add(cell,result[s],4);
            ui.flex(pair,cell);
            if(s==0) {
                swap=new Glyph(this,3);
                swap.setContentDescription("交换左右并写入小屏");
                ui.touch(swap,0xffeaf1ff,24,v->{ pick.swap(); changed(true); });
                pair.addView(swap,ui.dp(48),ui.dp(48));
            }
        }
        ui.add(box,pair,0);
        LinearLayout actions=ui.row(false);
        local=ui.action("本机双箱播放",CARD,BLUE,v->{
            refresh();
            if(both() && !busy()) LocalPair.open(this,pick.get(0),pick.get(1));
        });
        write=ui.action("写入小屏",BLUE,0xffe9f0ff,v->{
            pendingWrite=true; notice=null; advance();
        });
        ui.flex(actions,local); ui.gap(actions,8); ui.flex(actions,write);
        ui.add(box,actions,8);
        ui.add(page,box,3);
        outputReport=ui.text("",13,SOFT,false);
        ui.add(page,outputReport,11);
        scan=ui.action("",CARD,BLUE,v->scanAction());
        ui.add(page,scan,16);
        state=ui.text("",14,SOFT,false);
        state.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        ui.add(page,state,12);
        list=ui.row(true);
        ui.add(page,list,4);
        setContentView(area);
    }

    private boolean permitted(String permission) {
        return checkSelfPermission(permission)==PackageManager.PERMISSION_GRANTED;
    }
    private boolean connectOK() { return Build.VERSION.SDK_INT<31 || permitted(BLUETOOTH_CONNECT); }
    private boolean scanOK() { return Build.VERSION.SDK_INT<31?permitted(ACCESS_FINE_LOCATION):permitted(BLUETOOTH_SCAN); }
    private boolean enabled() {
        try {return bt!=null && connectOK() && bt.isEnabled();}
        catch(RuntimeException e) {return false;}
    }
    private boolean busy() {return writer!=null || bonding!=null;}
    private void reportOutputs(){
        if(!both() || audio==null){
            outputReport.setText("选好两箱后自动标记 L / R。播放前检查双路输出。");
            return;
        }
        int present=0;
        try {
            for(AudioDeviceInfo d:audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)){
                if(d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP) continue;
                if(d.getAddress().equalsIgnoreCase(pick.get(0)))present|=1;
                if(d.getAddress().equalsIgnoreCase(pick.get(1)))present|=2;
            }
            outputReport.setText(new String[]{
                "已配对，暂未检测到这两台音箱的音乐输出。",
                "系统只提供左箱输出，右箱暂不可用。",
                "系统只提供右箱输出，左箱暂不可用。",
                "检测到两路音乐输出。播放前会核对实际声道。"
            }[present]);
        }catch(RuntimeException e){outputReport.setText("暂时无法读取蓝牙音乐输出");}
    }
    private boolean both() {return ready && pick.complete() && bonded.contains(pick.get(0)) && bonded.contains(pick.get(1));}
    private boolean mini(BluetoothDevice d) {
        return d!=null && d.getType()!=DEVICE_TYPE_LE && PairSelection.isMiniToo(d.getName());
    }
    private void refresh() {
        ready=enabled();
        known.clear(); bonded.clear();
        if(ready) {
            try {
                Set<BluetoothDevice> paired=bt.getBondedDevices();
                if(paired!=null) for(BluetoothDevice d:paired) if(mini(d)) {
                    known.put(d.getAddress(),d);
                    bonded.add(d.getAddress());
                }
                known.putAll(nearby);
            } catch (RuntimeException e) {
                bonded.clear(); known.clear(); notice="暂时读不到配对信息，请打开蓝牙设置";
            }
        } else {
            nearby.clear();
            scanning=false;
        }
        draw();
    }
    private void draw() {
        reportOutputs();
        boolean allow=ready && !busy();
        settings.setVisibility(bt==null?View.GONE:View.VISIBLE);
        for(int s=0;s<2;s++) {
            String addr=pick.get(s);
            String name=addr==null?(s==0?"选择左箱":"选择右箱"):PairSelection.suffix(addr);
            if (confirmed[s] && !bonded.contains(addr)) {
                report[s]=null; confirmed[s]=false;
            }
            String progress=addr==null?"未选择":!ready?"未连接":report[s]!=null?report[s]:
                    bonded.contains(addr)?"已配对":"待配对";
            sides[s].setText(name);
            result[s].setText(progress);
            result[s].setTextColor(ready && report[s]!=null && !confirmed[s] && !busy()?WARN:SOFT);
            cells[s].setContentDescription((s==0?"左箱，":"右箱，")+name+"，"+progress);
            cells[s].setEnabled(allow);
            cells[s].setAlpha(ready?1f:.75f);
        }
        swap.setEnabled(allow && pick.complete());
        swap.setAlpha(swap.isEnabled()?1f:.45f);
        local.setEnabled(allow && both());
        write.setText(both() || !pick.complete()?"写入小屏":"重新配对");
        write.setEnabled(allow && pick.complete());
        boolean lacking=!connectOK() || !scanOK();
        scan.setText(scanning?"停止搜索":blocked && lacking?"打开权限设置":
                !connectOK()?"允许蓝牙并搜索":!ready?"打开蓝牙":!scanOK()?"授权并搜索":"搜索附近音箱");
        scan.setVisibility(bt==null?View.GONE:View.VISIBLE);
        scan.setEnabled(!busy());
        String message=bt==null?"此设备没有可用的蓝牙适配器":
                !connectOK()? (prompted?"请允许「附近的设备」权限":"授权后可选择已配对或附近的 MiniToo"):
                !ready?"蓝牙未开启":bonding!=null?"请在系统弹窗确认配对":
                writer!=null?"正在写入两块小屏，请保持音箱开启":
                scanning?"正在搜索 MiniToo…":notice!=null?notice:
                Build.VERSION.SDK_INT<31 && !scanOK()?"搜索附近音箱需开启定位权限":
                known.isEmpty()?"将音箱切到蓝牙配对模式后搜索":"选择 MiniToo · 按蓝牙地址末六位区分";
        if (!message.contentEquals(state.getText())) state.setText(message);
        list.removeAllViews();
        for(Map.Entry<String,BluetoothDevice> item:known.entrySet()) {
            String addr=item.getKey();
            LinearLayout line=ui.row(false); line.setBackground(ui.bg(CARD,14));
            line.setPadding(ui.dp(12),ui.dp(8),ui.dp(8),ui.dp(8));
            LinearLayout detail=ui.row(true);
            ui.add(detail,ui.text("MiniToo  "+PairSelection.suffix(addr),15,INK,true),0);
            ui.add(detail,ui.text(bonded.contains(addr)?"已配对":addr.equals(bonding)?"正在配对":"附近",13,SOFT,false),4);
            ui.flex(line,detail);
            for(int side=0;side<2;side++) {
                int s=side;
                boolean active=pick.sideOf(addr)==s;
                int color=s==0?BLUE:ORANGE;
                TextView b=ui.action(active?LABEL[s]:(s==0?"选左":"选右"),active?CARD:color,
                        active?color:(s==0?0xffedf3ff:0xfffff0e8),v->assign(s,addr));
                b.setContentDescription(PairSelection.suffix(addr)+(active?"已选为":"选为")+(s==0?"左箱":"右箱"));
                b.setEnabled(allow);
                ui.gap(line,5); line.addView(b);
            }
            ui.add(list,line,8);
        }
    }

    private void choose(int s) {
        if (!ready || busy()) return;
        if(known.isEmpty() && pick.get(s)==null) { if(!scanning) scanAction(); return; }
        List<String> addresses=new ArrayList<>(known.keySet());
        List<String> options=new ArrayList<>();
        for(String addr:addresses) options.add("MiniToo  "+PairSelection.suffix(addr)+(bonded.contains(addr)?"  已配对":"  附近"));
        if(pick.get(s)!=null) options.add("取消分配");
        AlertDialog.Builder dlg=new AlertDialog.Builder(this).setTitle(s==0?"选择左箱":"选择右箱")
            .setItems(options.toArray(new String[0]),(d,i)->assign(s,i<addresses.size()?addresses.get(i):null))
            .setNegativeButton("取消",null);
        if(!scanning) dlg.setPositiveButton("搜索附近",(d,i)->scanAction());
        dlg.show();
    }
    private void assign(int s,String addr) {
        if(!ready || busy() || (addr!=null && !known.containsKey(addr))) return;
        pick.assign(s,addr);
        changed(addr!=null);
    }
    private void changed(boolean pair) {
        prefs.edit().putString("left",pick.get(0)).putString("right",pick.get(1)).apply();
        Arrays.fill(report,null); Arrays.fill(confirmed,false); notice=null;
        pendingWrite=pick.complete();
        if(pair) advance(); else refresh();
    }
    private void advance() {
        refresh();
        if(busy() || !ready || !foreground) return;
        for(int s=0;s<2;s++) {
            String addr=pick.get(s);
            if(addr==null || bonded.contains(addr)) continue;
            BluetoothDevice d=known.get(addr);
            if(d==null) {
                notice="找不到已选音箱，请重新搜索"; draw(); return;
            }
            stopScan();
            bonding=addr;
            try {
                if(d.getBondState()==BOND_BONDING || d.createBond()) {
                    main.postDelayed(bondTimeout,45000);
                    draw(); return;
                }
            } catch(RuntimeException ignored) {}
            bonding=null; pendingWrite=false; notice="无法开始配对，请用蓝牙设置"; draw(); return;
        }
        if(pendingWrite && both()) writeScreens();
    }
    private void finishBond(boolean failed) {
        if(bonding==null) return;
        refresh();
        if(!bonded.contains(bonding) && !failed) return;
        boolean ok=bonded.contains(bonding);
        bonding=null;
        main.removeCallbacks(bondTimeout);
        if(ok) { notice=null; if(foreground) advance(); else draw(); }
        else { pendingWrite=false; notice="配对未完成，请重新选择或用蓝牙设置"; draw(); }
    }
    private void open(Intent i) {
        try { startActivity(i); }
        catch(RuntimeException e) { notice="请在系统设置中操作"; draw(); }
    }
    private void scanAction() {
        if(bt==null || busy()) return;
        if(scanning) { stopScan(); refresh(); return; }
        notice=null;
        if(!connectOK() || !scanOK()) {
            if(blocked) {
                open(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,Uri.fromParts("package",getPackageName(),null)));
                return;
            }
            prompted=true;
            requestPermissions(Build.VERSION.SDK_INT>=31?new String[]{BLUETOOTH_CONNECT,BLUETOOTH_SCAN}:
                    new String[]{ACCESS_COARSE_LOCATION,ACCESS_FINE_LOCATION},ACCESS);
            return;
        }
        if(!enabled()) {
            try { startActivityForResult(new Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE),ENABLE); }
            catch(RuntimeException e) { open(new Intent(Settings.ACTION_BLUETOOTH_SETTINGS)); }
            return;
        }
        if(Build.VERSION.SDK_INT<31) {
            LocationManager lm=getSystemService(LocationManager.class);
            if(lm!=null && !lm.isLocationEnabled()) {
                notice="请开启定位服务后重新搜索"; draw();
                open(new Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)); return;
            }
        }
        try {
            if(registered && bt.startDiscovery()) {
                nearby.clear();
                scanning=true;
                main.postDelayed(scanTimeout,22000);
            } else notice="无法开始搜索，请用蓝牙设置";
        } catch(RuntimeException e) { notice="请检查蓝牙和附近设备权限"; }
        refresh();
    }
    private void stopScan() {
        main.removeCallbacks(scanTimeout);
        if(!scanning) return;
        scanning=false;
        try { if(bt!=null && scanOK()) bt.cancelDiscovery(); } catch(RuntimeException ignored) {}
    }
    @Override public void onRequestPermissionsResult(int code,String[] permissions,int[] results) {
        super.onRequestPermissionsResult(code,permissions,results);
        if(code!=ACCESS) return;
        blocked=false;
        if(scanOK() && connectOK()) scanAction();
        else {
            for(String p:permissions) if(!permitted(p) && !shouldShowRequestPermissionRationale(p)) blocked=true;
            notice=Build.VERSION.SDK_INT>=31?"搜索需允许「附近的设备」权限":"搜索需允许精确定位权限";
            refresh();
        }
    }
    @Override protected void onActivityResult(int code,int resultCode,Intent data) {
        super.onActivityResult(code,resultCode,data);
        if(code==ENABLE && resultCode==RESULT_OK && enabled()) scanAction();
    }
    private final BroadcastReceiver receiver=new BroadcastReceiver() {
        @Override public void onReceive(Context c,Intent in) {
            String action=in.getAction();
            if(BluetoothAdapter.ACTION_STATE_CHANGED.equals(action)) {
                if(!enabled()) {
                    stopScan(); bonding=null; pendingWrite=false; main.removeCallbacks(bondTimeout);
                    if(writer!=null) writer.close();
                    Arrays.fill(report,null);
                }
                refresh(); return;
            }
            if(BluetoothAdapter.ACTION_DISCOVERY_FINISHED.equals(action)) {
                if(scanning) {
                    scanning=false; main.removeCallbacks(scanTimeout);
                    if(nearby.isEmpty()) notice="未发现附近的 MiniToo，请检查配对模式";
                    refresh();
                }
                return;
            }
            if(!enabled()) return;
            try {
                BluetoothDevice d=Build.VERSION.SDK_INT>=33?in.getParcelableExtra(EXTRA_DEVICE,BluetoothDevice.class)
                        :in.getParcelableExtra(EXTRA_DEVICE);
                if(d==null) return;
                if(ACTION_BOND_STATE_CHANGED.equals(action)) {
                    if(d.getAddress().equals(bonding)) {
                        finishBond(d.getBondState()==BOND_NONE);
                    } else {
                        if(pick.sideOf(d.getAddress())>=0 && d.getBondState()==BOND_NONE) {
                            report[pick.sideOf(d.getAddress())]=null;
                        }
                        refresh();
                        if(pendingWrite && both() && !busy()) advance();
                    }
                } else if(scanning && mini(d)) {
                    nearby.put(d.getAddress(),d); refresh();
                }
            } catch(RuntimeException e) { refresh(); }
        }
    };
    private byte[] artwork(int side) throws IOException {
        try(InputStream in=getResources().openRawResource(side==0?R.raw.left_art:R.raw.right_art)) {
            ByteArrayOutputStream data=new ByteArrayOutputStream();
            byte[] chunk=new byte[256];
            for(int n;(n=in.read(chunk))>0;) data.write(chunk,0,n);
            return data.toByteArray();
        }
    }
    private void writeScreens() {
        if(!foreground || !both() || busy()) return;
        stopScan(); pendingWrite=false; notice=null;
        String[] targets={pick.get(0),pick.get(1)};
        BluetoothDevice[] devices={known.get(targets[0]),known.get(targets[1])};
        PanelWriter job=writer=new PanelWriter();
        Arrays.fill(confirmed,false); Arrays.fill(report,"等待写入");
        draw();
        worker.execute(()->{
            try(job) {
                for(int side=0;side<2 && !Thread.currentThread().isInterrupted();side++) {
                    int s=side;
                    main.post(()->{ if(writer==job) {report[s]="正在写入"; draw();} });
                    String problem;
                    try { problem=job.send(devices[s],targets[s],artwork(s)); }
                    catch(IOException|RuntimeException e) {problem="图像读取失败";}
                    String error=problem;
                    main.post(()->{
                        if(writer!=job) return;
                        confirmed[s]=error==null;
                        report[s]=error==null?"已写入 "+LABEL[s]:error;
                        draw();
                    });
                }
            } finally {
                main.post(()->{ if(writer==job) { writer=null; refresh(); } });
            }
        });
    }
    @Override protected void onResume() {
        super.onResume();
        foreground=true;
        refresh();
        if(bt!=null && Build.VERSION.SDK_INT>=31 && !connectOK() && !prompted &&
            !prefs.getBoolean("nearbyRequested",false)){
            prefs.edit().putBoolean("nearbyRequested",true).apply();
            scanAction();
            return;
        }
        if(bonding!=null) finishBond(false);
        else if(pendingWrite && ready && !busy()) advance();
    }
    @Override protected void onPause() {
        foreground=false;
        super.onPause();
    }
    @Override protected void onStart() {
        super.onStart();
        if(audio!=null)audio.registerAudioDeviceCallback(monitor,main);
    }
    @Override protected void onStop() {
        if(audio!=null)audio.unregisterAudioDeviceCallback(monitor);
        stopScan();
        super.onStop();
    }
    @Override protected void onSaveInstanceState(Bundle b) {
        super.onSaveInstanceState(b);
        b.putString("bonding",bonding); b.putBoolean("pendingWrite",pendingWrite);
        b.putBoolean("blocked",blocked); b.putBoolean("prompted",prompted);
        b.putBoolean("interrupted",writer!=null);
    }
    @Override protected void onDestroy() {
        main.removeCallbacksAndMessages(null);
        if(registered) unregisterReceiver(receiver);
        if(writer!=null) {writer.close(); writer=null;}
        worker.shutdownNow();
        super.onDestroy();
    }
}
