package app.codes.share;

import android.bluetooth.BluetoothSocket;
import android.content.Context;
import android.content.SharedPreferences;
import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.*;
import javax.crypto.SecretKey;

/** Pick one responding transport before sending anything. No fallback is
 * allowed after the user request or a code offer has been written. */
final class MacConnection implements Closeable {
    enum Route { USB, WIFI, BLUETOOTH, INTERNET }
    private static final ScheduledThreadPoolExecutor clock = new ScheduledThreadPoolExecutor(1,
        r -> {Thread t = new Thread(r,"Codes timeout"); t.setDaemon(true); return t;});
    private static final ExecutorService workers=Executors.newCachedThreadPool(
        r -> {Thread t = new Thread(r,"Codes route"); t.setDaemon(true); return t;});
    static { clock.setRemoveOnCancelPolicy(true); }
    final Route route;
    final String ip;
    final DataInputStream in;
    final OutputStream out;
    final byte[] challenge=new byte[32];
    private final Closeable connection;
    private ScheduledFuture<?> expiry;

    private MacConnection(Route route,String ip,Closeable connection,InputStream in,OutputStream out) {
        this.route=route;
        this.ip=ip;
        this.connection=connection;
        this.in=new DataInputStream(in);
        this.out=out;
    }

    static void closeQuietly(Closeable c) {
        try { c.close(); } catch (Exception ignored) {}
    }
    static ScheduledFuture<?> timeout(Closeable resource, int millis) {
        return clock.schedule(() -> closeQuietly(resource),millis,TimeUnit.MILLISECONDS);
    }

    static MacConnection bluetooth(BluetoothSocket s) throws IOException {
        return new MacConnection(Route.BLUETOOTH,null,s,s.getInputStream(),s.getOutputStream());
    }

    static MacConnection internet(Process process) {
        return new MacConnection(Route.INTERNET,null,() -> {
            process.destroy();
            closeQuietly(process.getInputStream());
            closeQuietly(process.getOutputStream());
        },process.getInputStream(),process.getOutputStream());
    }

    static MacConnection tcp(String addr) throws IOException {
        Socket s=new Socket();
        try {
            s.setTcpNoDelay(true);
            s.connect(new InetSocketAddress(addr,MacRoute.PORT),1800);
            boolean usb=MacRoute.USB.equals(addr);
            return new MacConnection(usb ? Route.USB : Route.WIFI, usb ? null : s.getInetAddress().getHostAddress(),
                s,s.getInputStream(),s.getOutputStream());
        } catch (IOException | RuntimeException e) {
            closeQuietly(s);
            throw e;
        }
    }

    synchronized void expires(int millis) {
        if (expiry!=null) expiry.cancel(false);
        expiry=timeout(connection,millis);
    }

    @Override public synchronized void close() {
        if (expiry!=null) expiry.cancel(false);
        closeQuietly(connection);
    }

    /** At most one race per user action or pending source. Cancel losing
     * readers and interrupt a Bluetooth scan as soon as a route wins. */
    static final class Dial implements Closeable {
        private final List<Future<?>> tasks=new ArrayList<>();
        private final Set<MacConnection> opening=new HashSet<>();
        private final CompletableFuture<MacConnection> winner=new CompletableFuture<>();
        private boolean stopped;
        private int pending;
        private MacConnection selected;

        private synchronized void start(int delay, Callable<MacConnection> connect) {
            if (stopped) return;
            pending++;
            tasks.add(workers.submit(() -> {
                MacConnection c=null;
                try {
                    if (delay>0) Thread.sleep(delay);
                    if (winner.isDone()) return;
                    c=connect.call();
                    synchronized (this) {
                        if (stopped || winner.isDone()) return;
                        opening.add(c);
                    }
                    c.expires(c.route==Route.INTERNET ? 7000 : 2500);
                    c.in.readFully(c.challenge);
                    synchronized (this) {
                        if (stopped || winner.isDone()) return;
                        opening.remove(c);
                        selected=c;
                        winner.complete(c);
                        c=null;
                    }
                } catch (Exception ignored) {
                    // A missing route is expected on isolated or offline networks.
                } finally {
                    synchronized (this) {
                        if (c!=null) opening.remove(c);
                        if (--pending==0) winner.completeExceptionally(new IOException());
                    }
                    if (c!=null) c.close();
                }
            }));
        }

        MacConnection setup(BluetoothMac.Setup setup) throws Exception {
            synchronized (this) {
                if (stopped) throw new IOException();
                start(0,setup::open);
            }
            try { return winner.get(7,TimeUnit.SECONDS); }
            finally { cancelAttempts(); }
        }

        MacConnection open(Context c,SharedPreferences prefs,SecretKey key,String alias,
                           String host,String ip,boolean usb,boolean pairing,Route only) throws Exception {
            boolean bluetooth=!pairing && prefs.getBoolean(BluetoothMac.ENABLED,false) && BluetoothMac.available(c);
            synchronized (this) {
                if (stopped) throw new IOException();
                if (usb && (only==null || only==Route.USB)) start(0,() -> tcp(MacRoute.USB));
                if (only==null || only==Route.WIFI) {
                    for (String addr : MacRoute.addresses(host,ip,false)) {
                        int delay=(usb && only==null ? 120 : 0)+(addr.equals(ip) ? 0 : 240);
                        start(delay,() -> tcp(addr));
                    }
                }
                if (bluetooth && (only==null || only==Route.BLUETOOTH)) {
                    Context app=c.getApplicationContext();
                    start(only==null ? 90 : 0,() -> BluetoothMac.open(app,alias,key));
                }
                if (!pairing && (only==null || only==Route.INTERNET) && prefs.contains(InternetMac.ENTRY)) {
                    Context app=c.getApplicationContext();
                    // Local paths get a head start. Only an explicitly opted-in
                    // connection can start an internet transport.
                    start(only==null ? (bluetooth ? 1800 : 700) : 0,() -> InternetMac.open(app,prefs,key,alias));
                }
                if (pending==0) throw new IOException();
            }
            try { return winner.get(10,TimeUnit.SECONDS); }
            finally { cancelAttempts(); }
        }

        private synchronized void cancelAttempts() {
            stopped=true;
            for (Future<?> task:tasks) task.cancel(true);
            for (MacConnection c:opening) c.close();
            opening.clear();
            tasks.clear();
        }

        @Override public synchronized void close() {
            cancelAttempts();
            winner.cancel(false);
            if (selected!=null) selected.close();
        }
    }
}
