package studio.jiayu.minitoo.stereopair;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothSocket;
import java.io.IOException;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/** Owns one secure SPP stream. The watchdog closes the stream to unblock connect and read. */
final class PanelWriter implements AutoCloseable {
    private static final UUID SPP = UUID.fromString("00001101-0000-1000-8000-00805f9b34fb");
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();
    private BluetoothSocket current;
    private ScheduledFuture<?> timeout;
    private int ticket;
    private boolean cancelled;
    private PanelProtocol.Stage stage;
    private boolean expired;

    private void closeQuietly(BluetoothSocket socket) {
        if (socket!=null) try { socket.close(); } catch (IOException ignored) {}
    }
    private synchronized void arm(PanelProtocol.Stage next, int delay) throws IOException {
        if (cancelled || expired) throw new IOException();
        if (timeout!=null) timeout.cancel(false);
        int mine=++ticket;
        stage=next;
        timeout=timer.schedule(() -> {
            BluetoothSocket socket;
            synchronized (PanelWriter.this) {
                if (mine != ticket) return;
                expired=true;
                socket=current;
            }
            closeQuietly(socket);
        },delay,TimeUnit.MILLISECONDS);
    }
    private synchronized String fault() {
        if (cancelled) return "已取消";
        if (stage==PanelProtocol.Stage.REQUEST) return "未请求图像";
        if (stage==PanelProtocol.Stage.IMAGE) return "未收到回执";
        return expired ? "连接超时" : "小屏未连接";
    }
    // Null is returned only for a complete, acknowledged image transfer.
    String send(BluetoothDevice device, String selected, byte[] frame) {
        BluetoothSocket socket=null;
        try {
            synchronized (this) {
                if (cancelled) return "已取消";
                expired=false;
                stage=PanelProtocol.Stage.CONNECT;
            }
            if (device==null || !selected.equals(device.getAddress()) ||
                    !PairSelection.isMiniToo(device.getName()) || device.getBondState()!=BluetoothDevice.BOND_BONDED)
                return "请重新配对";
            socket=device.createRfcommSocketToServiceRecord(SPP);
            synchronized (this) {
                if (cancelled) return "已取消";
                current=socket;
            }
            arm(PanelProtocol.Stage.CONNECT,6500);
            socket.connect();
            Thread.sleep(400);
            PanelProtocol.send(frame,socket.getInputStream(),socket.getOutputStream(),this::arm);
            synchronized (this) {
                if (expired || cancelled) return fault();
                ticket++;
            }
            return null;
        } catch (SecurityException e) {
            return "蓝牙权限已关闭";
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return "已取消";
        } catch (IOException | RuntimeException e) {
            return fault();
        } finally {
            synchronized (this) {
                ticket++;
                if (timeout!=null) timeout.cancel(false);
                current=null;
            }
            closeQuietly(socket);
        }
    }
    @Override public void close() {
        BluetoothSocket socket;
        synchronized (this) {
            cancelled=true;
            ticket++;
            socket=current;
        }
        timer.shutdownNow();
        closeQuietly(socket);
    }
}
