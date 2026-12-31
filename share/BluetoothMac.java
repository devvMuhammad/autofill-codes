package app.codes.share;

import android.Manifest;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.ParcelUuid;
import android.os.SystemClock;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Look up the paired Mac on demand. Only the generic Codes service is scanned.
 * No location, OS pairing, permanent service or periodic phone wakeup. */
final class BluetoothMac {
    static final String ENABLED = "nearby";
    static final String[] PERMISSIONS = { Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT };
    private static final UUID SERVICE = UUID.fromString("E543BF73-EF04-443B-B556-1506041A4D67");
    private static final UUID CHANNEL = UUID.fromString("680F56C4-1B77-4A69-A4D3-B8E43DCCFBF7");
    private static final UUID SETUP = UUID.fromString("6CBE75BB-E336-4386-BABD-E20CDF0D78E4");
    private static volatile Endpoint cached;

    static final class Setup {
        final MacRoute.Invite invite;
        final BluetoothDevice device;
        Setup(BluetoothDevice device, MacRoute.Invite invite) {
            this.device = device;
            this.invite = invite;
        }
        MacConnection open() throws IOException {
            return BluetoothMac.connect(new Endpoint("",device,invite.port),3500);
        }
    }

    static boolean permitted(Context c) {
        for (String p : PERMISSIONS) if (c.checkSelfPermission(p)!=PackageManager.PERMISSION_GRANTED) return false;
        return true;
    }

    static boolean available(Context c) {
        if (!permitted(c)) return false;
        try {
            BluetoothManager manager = c.getSystemService(BluetoothManager.class);
            return manager!=null && manager.getAdapter()!=null && manager.getAdapter().isEnabled();
        } catch (RuntimeException e) { return false; }
    }

    static void clear() { cached = null; }

    private static final class Endpoint {
        final String alias;
        final BluetoothDevice device;
        final int psm;
        final long until = SystemClock.elapsedRealtime()+120000;
        Endpoint(String alias, BluetoothDevice device, int psm) {
            this.alias=alias;
            this.device=device;
            this.psm=psm;
        }
    }

    private static int channel(byte[] bytes, SecretKey key) throws Exception {
        if (bytes == null || bytes.length != 31) throw new IOException();
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,key,new GCMParameterSpec(128,bytes,0,12));
        cipher.updateAAD("Codes Bluetooth v1".getBytes(StandardCharsets.US_ASCII));
        byte[] value = cipher.doFinal(bytes,12,bytes.length-12);
        if (value.length != 3 || value[0] != 1) throw new IOException();
        int port = (value[1] & 255) * 256 + (value[2] & 255);
        if (port < 1 || port > 255) throw new IOException();
        return port;
    }

    @SuppressWarnings("deprecation") // Both GATT callback forms are needed on Android 12–16.
    private static final class Lookup extends BluetoothGattCallback {
        private final UUID field;
        Lookup(UUID field) { this.field=field; }
        private final CountDownLatch finished = new CountDownLatch(1);
        private volatile byte[] result;
        @Override public void onConnectionStateChange(BluetoothGatt g, int status, int next) {
            try {
                if (status==BluetoothGatt.GATT_SUCCESS && next==BluetoothProfile.STATE_CONNECTED && g.discoverServices()) return;
            } catch (RuntimeException ignored) {}
            finished.countDown();
        }
        @Override public void onServicesDiscovered(BluetoothGatt g,int status) {
            try {
                BluetoothGattService service = g.getService(SERVICE);
                BluetoothGattCharacteristic c = service==null ? null : service.getCharacteristic(field);
                if (status==BluetoothGatt.GATT_SUCCESS && c!=null && g.readCharacteristic(c)) return;
            } catch (RuntimeException ignored) {}
            finished.countDown();
        }
        @Override public void onCharacteristicRead(BluetoothGatt g, BluetoothGattCharacteristic c, int status) {
            onCharacteristicRead(g,c,c.getValue(),status);
        }
        @Override public void onCharacteristicRead(BluetoothGatt g, BluetoothGattCharacteristic c, byte[] bytes,int status) {
            if (status==BluetoothGatt.GATT_SUCCESS && field.equals(c.getUuid())) result=bytes;
            finished.countDown();
        }
        byte[] read(Context context, BluetoothDevice device, long deadline) throws Exception {
            BluetoothGatt g=device.connectGatt(context,false,this,BluetoothDevice.TRANSPORT_LE);
            if (g==null) throw new IOException();
            try {
                if (!finished.await(Math.min(3200,deadline-SystemClock.elapsedRealtime()),TimeUnit.MILLISECONDS))
                    throw new IOException();
                if (result==null) throw new IOException();
                return result;
            } finally { g.close(); }
        }
    }

    private static MacConnection connect(Endpoint endpoint, int millis) throws IOException {
        // The channel is unbonded. The app verifies the encrypted descriptor
        // and uses the same authenticated frames as the USB and LAN paths.
        BluetoothSocket socket=endpoint.device.createInsecureL2capChannel(endpoint.psm);
        ScheduledFuture<?> timer=MacConnection.timeout(socket,millis);
        try {
            socket.connect();
            return MacConnection.bluetooth(socket);
        } catch (IOException | RuntimeException e) {
            MacConnection.closeQuietly(socket);
            throw e;
        } finally { timer.cancel(false); }
    }

    static MacConnection open(Context c, String alias, SecretKey key) throws Exception {
        if (!available(c)) throw new IOException();
        long deadline=SystemClock.elapsedRealtime()+5400;
        Endpoint last=cached;
        if (last!=null && last.alias.equals(alias) && last.until>SystemClock.elapsedRealtime()) {
            try { return connect(last,1200); }
            catch (IOException | RuntimeException e) { if (cached==last) clear(); }
        }
        return scan(c, deadline, (device,until) -> {
            byte[] data = new Lookup(CHANNEL).read(c,device,until);
            Endpoint endpoint=new Endpoint(alias,device,channel(data,key));
            if (Thread.interrupted()) throw new InterruptedException();
            MacConnection connection=connect(endpoint,1800);
            cached=endpoint;
            return connection;
        });
    }

    static Setup findSetup(Context c) throws Exception {
        if (!available(c)) throw new IOException();
        return scan(c,SystemClock.elapsedRealtime()+15000,(device,until) -> {
            byte[] data = new Lookup(SETUP).read(c,device,until);
            return new Setup(device,MacRoute.invite(data));
        });
    }

    private interface Match<T> { T check(BluetoothDevice device,long deadline) throws Exception; }
    private static <T> T scan(Context c,long deadline,Match<T> match) throws Exception {
        if (Thread.interrupted()) throw new InterruptedException();
        BluetoothLeScanner scanner = c.getSystemService(BluetoothManager.class).getAdapter().getBluetoothLeScanner();
        if (scanner==null) throw new IOException();
        BlockingQueue<BluetoothDevice> devices = new ArrayBlockingQueue<>(8);
        Set<BluetoothDevice> seen = ConcurrentHashMap.newKeySet();
        ScanCallback callback = new ScanCallback() {
            @Override public void onScanResult(int type,ScanResult r) {
                if (r!=null && r.getDevice()!=null && seen.size()<8 && seen.add(r.getDevice())) devices.offer(r.getDevice());
            }
        };
        ScanFilter filter=new ScanFilter.Builder().setServiceUuid(new ParcelUuid(SERVICE)).build();
        ScanSettings settings=new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build();
        scanner.startScan(Collections.singletonList(filter),settings,callback);
        try {
            while (SystemClock.elapsedRealtime()<deadline) {
                BluetoothDevice device=devices.poll(deadline-SystemClock.elapsedRealtime(),TimeUnit.MILLISECONDS);
                if (device==null) break;
                try {
                    return match.check(device,deadline);
                } catch (InterruptedException cancelled) { throw cancelled; }
                catch (Exception notOurs) { /* Another Mac advertising Codes. */ }
            }
        } finally {
            try { scanner.stopScan(callback); } catch (RuntimeException ignored) {}
        }
        throw new IOException();
    }
}
