package app.codes.share;

import android.content.Context;
import android.os.SystemClock;
import java.io.*;
import java.util.concurrent.*;
import okhttp3.*;
import okio.ByteString;

/** One reader per exchange. Keep at most one authenticated, idle WebSocket
 * briefly in memory. There is no service, wake lock or background keepalive.
 * All access to the reusable connection is guarded by EdgeMac.class. */
final class EdgeMac implements Closeable {
    private static OkHttpClient client;
    private static synchronized OkHttpClient client(Context context) {
        if (client == null) {
            OkHttp.INSTANCE.initialize(context.getApplicationContext());
            client = new OkHttpClient.Builder()
                .followRedirects(false).followSslRedirects(false)
                .retryOnConnectionFailure(false)
                .connectTimeout(5,TimeUnit.SECONDS).readTimeout(7,TimeUnit.SECONDS)
                .writeTimeout(5,TimeUnit.SECONDS).build();
        }
        return client;
    }

    private static EdgeMac idle;
    private static long generation;
    private final Link link;
    private ScheduledFuture<?> expiry;
    private final BlockingQueue<byte[]> frames = new ArrayBlockingQueue<>(4);
    private static final byte[] EOF = new byte[0];
    private int count;

    private EdgeMac(Link link) {
        this.link = link;
        link.active = this;
        link.uses++;
    }

    private MacConnection connection() {
        return new MacConnection(MacConnection.Route.INTERNET,null,this,input,output);
    }

    static MacConnection open(Context c, String ticket) throws IOException {
        return open(c,ticket,null,null); // QR setup rooms are always single-use.
    }

    static MacConnection open(Context c,String ticket,String alias,String encrypted) throws IOException {
        if (!PairQr.validTicket(ticket) || Thread.currentThread().isInterrupted()) throw new IOException();
        Request.Builder request = new Request.Builder().url("wss://codes-relay.mamjad.dev/v1")
            .header("Authorization","Bearer " + ticket);
        if (alias!=null) request.header("X-Codes-Reuse","1");
        OkHttpClient transport = client(c);
        synchronized (EdgeMac.class) {
            Link link = new Link(alias,encrypted);
            EdgeMac channel = new EdgeMac(link);
            link.socket = transport.newWebSocket(request.build(),link);
            return channel.connection();
        }
    }

    static synchronized boolean available(String alias,String encrypted) {
        return idle!=null && alias!=null && alias.equals(idle.link.alias) &&
            encrypted!=null && encrypted.equals(idle.link.encrypted) && idle.link.fresh();
    }

    static synchronized MacConnection resume(String alias,String encrypted) throws IOException {
        if (!available(alias,encrypted)) throw new IOException();
        Link link = idle.link;
        idle.expiry.cancel(false);
        idle = null;
        EdgeMac channel = new EdgeMac(link);
        // Request a new challenge. No offer or user data has been sent yet.
        if (!link.socket.send(ByteString.of((byte)0))) { link.discard(); throw new IOException(); }
        return channel.connection();
    }

    // Only called after checking the final AES-GCM acknowledgment. An old
    // timeout or close callback cannot cancel a later exchange on this link.
    void acknowledged() {
        synchronized (EdgeMac.class) {
            if (link.active!=this || !link.fresh() || idle!=null || !frames.isEmpty()) return;
            link.active = null;
            idle = this;
            expiry = MacConnection.timeout(() -> {
                synchronized (EdgeMac.class) { if (idle==this) link.discard(); }
            },(int)Math.min(45000,Math.max(1,link.until-SystemClock.elapsedRealtime())));
        }
    }

    static synchronized void clear() {
        generation++;
        if (idle!=null) idle.link.discard();
    }

    private static final class Link extends WebSocketListener {
        final String alias, encrypted;
        final long created = generation;
        final long until = SystemClock.elapsedRealtime()+85000;
        WebSocket socket;
        EdgeMac active;
        int uses;
        Link(String alias,String encrypted) { this.alias=alias; this.encrypted=encrypted; }

        boolean fresh() {
            return alias!=null && created==generation && uses<12 && SystemClock.elapsedRealtime()<until;
        }
        void discard() {
            if (idle!=null && idle.link==this) {
                idle.expiry.cancel(false);
                idle=null;
            }
            if (active!=null) {
                active.frames.offer(EOF);
                active=null;
            }
            socket.cancel();
        }
        @Override public void onMessage(WebSocket ws, ByteString data) {
            synchronized (EdgeMac.class) {
                if (active==null || ++active.count>3 || (active.count==1 && data.size()!=32) ||
                    data.size()==0 || data.size()>256 || !active.frames.offer(data.toByteArray())) discard();
            }
        }
        @Override public void onMessage(WebSocket ws, String text) {
            synchronized (EdgeMac.class) { discard(); }
        }
        @Override public void onFailure(WebSocket ws, Throwable error, Response response) {
            synchronized (EdgeMac.class) { discard(); }
        }
        @Override public void onClosing(WebSocket ws, int code, String reason) {
            synchronized (EdgeMac.class) {
                ws.close(1000,null);
                discard();
            }
        }
    }

    private final InputStream input = new InputStream() {
        private ByteArrayInputStream current;
        private boolean ended;
        @Override public int read(byte[] b, int off, int len) throws IOException {
            if (len == 0) return 0;
            if (ended) return -1;
            if (current == null || current.available() == 0) {
                try {
                    byte[] data = frames.take();
                    if (data == EOF) { ended = true; return -1; }
                    current = new ByteArrayInputStream(data);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    throw new InterruptedIOException();
                }
            }
            return current.read(b,off,len);
        }
        @Override public int read() throws IOException {
            byte[] one = new byte[1];
            return read(one,0,1) == 1 ? one[0] & 255 : -1;
        }
    };
    private final OutputStream output = new OutputStream() {
        @Override public void write(int value) throws IOException { throw new IOException(); }
        @Override public void write(byte[] data,int pos,int size) throws IOException {
            if (size < 1 || size > 256 || !link.socket.send(ByteString.of(data,pos,size))) throw new IOException();
        }
    };

    @Override public void close() {
        synchronized (EdgeMac.class) {
            if (link.active==this) link.discard();
        }
    }
}
