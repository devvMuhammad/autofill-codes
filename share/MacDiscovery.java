package app.codes.share;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Handler;
import android.os.Looper;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/** A user-started, time-limited Bonjour search. Nothing is trusted until the
 * user compares the fingerprint with the one displayed on their Mac. */
final class MacDiscovery implements NsdManager.DiscoveryListener {
    static final String TYPE = "_codes-pair._tcp";
    interface UI {
        void show(String[] devices);
        void resolved(String host, String address, String key);
        void failed();
    }

    private final Map<String,NsdServiceInfo> devices = new LinkedHashMap<>();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final NsdManager manager;
    private final UI ui;
    private boolean closed, resolving;

    MacDiscovery(Context context, UI ui) {
        this.manager = context.getSystemService(NsdManager.class);
        this.ui = ui;
    }

    void start() {
        try {
            manager.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, this);
            main.postDelayed(this::fail, 45000);
            draw();
        } catch (RuntimeException e) { fail(); }
    }

    void stop() {
        if (closed) return;
        closed = true;
        main.removeCallbacksAndMessages(null);
        try { manager.stopServiceDiscovery(this); }
        catch (RuntimeException ignored) {}
    }

    private void fail() {
        if (closed) return;
        stop();
        ui.failed();
    }

    private void draw() {
        if (!closed && !resolving) ui.show(devices.keySet().toArray(new String[0]));
    }

    @Override public void onServiceFound(NsdServiceInfo service) {
        main.post(() -> {
            String name = service.getServiceName();
            if (closed || resolving || name == null || !name.startsWith("Codes – ") || devices.size() >= 12) return;
            if (!name.substring(8).matches("[a-zA-Z0-9-]{1,48}( \\([0-9]+\\))?")) return;
            if (devices.put(name, service) == null) draw();
        });
    }

    @Override public void onServiceLost(NsdServiceInfo service) {
        main.post(() -> { if (!closed && devices.remove(service.getServiceName()) != null) draw(); });
    }

    @Override public void onStartDiscoveryFailed(String type, int error) { main.post(this::fail); }
    @Override public void onStopDiscoveryFailed(String type, int error) { main.post(this::fail); }
    @Override public void onDiscoveryStarted(String type) {}
    @Override public void onDiscoveryStopped(String type) { main.post(this::fail); }

    private static String value(NsdServiceInfo service, String field) {
        byte[] bytes = service.getAttributes().get(field);
        return bytes == null ? "" : new String(bytes, StandardCharsets.US_ASCII);
    }

    // One-shot resolve is available on Android 12 and 13 as well.
    @SuppressWarnings("deprecation")
    void resolve(String name) {
        if (closed || resolving) return;
        NsdServiceInfo device = devices.get(name);
        if (device == null) { draw(); return; }
        resolving = true;
        main.postDelayed(this::fail, 8000);
        try {
            manager.resolveService(device, new NsdManager.ResolveListener() {
                @Override public void onResolveFailed(NsdServiceInfo device, int error) { main.post(MacDiscovery.this::fail); }
                @Override public void onServiceResolved(NsdServiceInfo service) {
                    main.post(() -> {
                        if (closed) return;
                        InetAddress address = service.getHost();
                        String host = value(service,"host"), key = value(service,"key");
                        if (service.getPort() != 47853 || !"1".equals(value(service,"v"))
                                || !host.matches("[A-Za-z0-9-]{1,63}\\.local")
                                || !key.matches("[A-Za-z0-9_-]{120,128}")
                                || address == null || address.isLoopbackAddress() || address.isMulticastAddress()
                                || address.isAnyLocalAddress()) { fail(); return; }
                        stop();
                        ui.resolved(host, address.getHostAddress(), key);
                    });
                }
            });
        } catch (RuntimeException e) { fail(); }
    }
}
