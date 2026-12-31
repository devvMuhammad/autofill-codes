package app.codes.share;

import android.app.*;
import android.content.*;
import android.os.Bundle;
import android.security.keystore.*;
import java.util.Base64;
import android.view.WindowManager;
import android.widget.Toast;
import java.io.*;
import android.provider.Settings;
import java.security.*;
import java.security.spec.*;

import javax.crypto.*;
import javax.crypto.spec.*;

public final class ShareActivity extends Activity {
    private static final String ALIAS = "codes.share";
    private SharedPreferences prefs;
    private ShareUi ui;
    private boolean pairing, active, wireless, home, returnHome, usb;
    private MacDiscovery discovery;
    private QrScanner scanner;
    private PairQr invite;
    private String approvedTicket;
    private boolean scanning, picking;
    private int scanGeneration;
    private static final int CAMERA = 4, PICK_QR = 5;
    private Thread nearbyScan;
    private BluetoothMac.Setup nearbySetup;
    private String host, fallback, code, fingerprint;
    private byte[] publicKey;
    private SecretKey key;
    private volatile MacConnection.Dial connection;
    private String awaiting, pairedAlias;

    private final Runnable clearTest = () -> {
        if (home && !active) ui.connection(ShareUi.Connection.PAIRED);
    };
    private final Runnable checkNewPair = () -> {
        if (home && !active && !isFinishing() && !isDestroyed() && prefs.contains(InternetMac.ENTRY))
            submit(MacConnection.Route.INTERNET);
    };
    private static String encode(byte[] b) { return Base64.getEncoder().encodeToString(b); }

    @Override public void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        prefs = getSharedPreferences("link", MODE_PRIVATE);
        ui = new ShareUi(this);
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::back);
        }
        try {
            Intent i = getIntent();
            pairing = "app.codes.share.PAIR".equals(i.getAction()) && i.getComponent() != null
                && "app.codes.share.UsbSetup".equals(i.getComponent().getClassName());
            if (pairing) {
                usb = i.getBooleanExtra("usb",false);
                host = i.getStringExtra("host");
                fallback = i.getStringExtra("ip");
                if (host == null || !host.matches("[A-Za-z0-9-]{1,63}\\.local") ||
                    fallback == null || !fallback.matches("[0-9.]{7,15}")) throw new IOException();
                prepareKey(i.getStringExtra("mac"));
                startPage();
            } else if (prefs.contains("host")) {
                loadMac();
                if (Intent.ACTION_SEND.equals(i.getAction())) {
                    code = CodeText.selected(i.getCharSequenceExtra(Intent.EXTRA_TEXT));
                    if (code == null) {
                        ui.begin(false,null);
                        ui.symbol(R.drawable.alert,true);
                        ui.title("Select just the code","Share 4–8 letters or digits. Leave out the rest of the message.");
                        ui.actions("Done",this::finish,null,null);
                        return;
                    }
                }
                startPage();
            } else welcome();
        } catch (Exception e) { unavailable(); }
    }

    private void loadMac() throws Exception {
        usb = prefs.getBoolean(MacRoute.USB_ENABLED, false);
        host = prefs.getString("host", "");
        fallback = prefs.getString("ip", "");
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        pairedAlias = prefs.getString("alias", "");
        key = (SecretKey)store.getKey(pairedAlias, null);
        if (key == null) throw new IOException();
    }

    private String macName() { return host.replace(".local",""); }

    private void unavailable() {
        ui.begin(false,null);
        ui.symbol(R.drawable.alert,true);
        ui.title("Set up again","Open Android settings in Codes on your Mac to start a new pairing.");
        ui.pairingChoices(this::startQr,this::startNearbySetup,this::findMac);
    }

    private void welcome() {
        clearQr();
        home = returnHome = usb = wireless = pairing = false;
        pairedAlias = host = fallback = code = fingerprint = null;
        publicKey = null;
        key = null;
        ui.begin(false,this::help);
        ui.welcome(this::startQr,this::startNearbySetup,this::findMac);
    }

    // The dispatcher handles Back from Android 13 onward.
    @SuppressWarnings("deprecation")
    @Override public void onBackPressed() { back(); }

    private void back() {
        if (!active && (discovery != null || wireless)) {
            if (discovery != null) discovery.stop();
            discovery = null;
            cancelNearbyScan();
            clearQr();
            pairing = wireless = false;
            if (returnHome) {
                try { loadMac(); startPage(); } catch (Exception e) { unavailable(); }
            } else welcome();
        } else finish();
    }

    private void cancelNearbyScan() {
        if (nearbyScan!=null) nearbyScan.interrupt();
        nearbyScan=null;
        nearbySetup=null;
    }

    private void stopCamera() {
        if (scanner != null) scanner.close();
        scanner = null;
    }

    private void clearQr() {
        stopCamera();
        scanGeneration++;
        scanning = picking = false;
        invite = null;
        approvedTicket = null;
    }

    private void startQr() {
        if (active) return;
        if (home) returnHome = true;
        if (discovery != null) discovery.stop();
        discovery = null;
        cancelNearbyScan();
        clearQr();
        home = usb = pairing = false;
        wireless = scanning = true;
        ui.begin(false,null);
        if (checkSelfPermission(android.Manifest.permission.CAMERA) == android.content.pm.PackageManager.PERMISSION_GRANTED)
            openCamera();
        else requestPermissions(new String[]{android.Manifest.permission.CAMERA},CAMERA);
    }

    private void openCamera() {
        if (!scanning || picking || scanner != null || isDestroyed() || isFinishing()) return;
        if (checkSelfPermission(android.Manifest.permission.CAMERA) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            cameraUnavailable();
            return;
        }
        scanner = new QrScanner(ui.camera(this::pickImage,this::back),text -> {
            if (text == null) cameraUnavailable(); else scanned(text);
        });
    }

    private void cameraUnavailable() {
        clearQr();
        ui.begin(false,null);
        ui.symbol(R.drawable.qr,false);
        ui.title("Use a QR image","Allow camera access to scan directly, or open a fresh QR image from Codes on your Mac. Images are processed only on this phone.");
        ui.actions("Open QR image",this::pickImage,"Cancel",this::back);
    }

    @SuppressWarnings("deprecation")
    private void pickImage() {
        stopCamera();
        scanning = picking = true;
        try {
            startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("image/*").putExtra(Intent.EXTRA_LOCAL_ONLY,true),PICK_QR);
        } catch (ActivityNotFoundException | SecurityException e) {
            qrProblem("Image picker unavailable","Allow camera access to scan the code, or pair over a local connection.");
        }
    }

    @Override @SuppressWarnings("deprecation")
    protected void onActivityResult(int request,int result,Intent data) {
        super.onActivityResult(request,result,data);
        if (request!=PICK_QR || !picking || !scanning) return;
        if (result!=RESULT_OK || data==null) {
            picking=false;
            openCamera();
            return;
        }
        final int generation=scanGeneration;
        ui.begin(false,null);
        ui.title("Reading QR image","Checking the invitation on this phone.");
        ui.waiting();
        ui.actions(null,null,"Cancel",this::back);
        new Thread(() -> {
            String text=null;
            try { text=QrScanner.image(getApplicationContext(),data.getData()); }
            catch (IOException | RuntimeException ignored) {}
            final String decoded=text;
            runOnUiThread(() -> {
                if (generation==scanGeneration && picking && !isDestroyed() && !isFinishing()) scanned(decoded);
            });
        },"Codes QR image").start();
    }

    private void scanned(String text) {
        clearQr();
        if (text != null && text.startsWith("https://github.com/devvMuhammad/autofill-codes/releases")) {
            qrProblem("You already have the app","Click Show pairing QR on your Mac. Then scan the new code here.");
            return;
        }
        if (text==null) {
            qrProblem("Can’t read this image","Choose a clear image of the whole QR code, including its white border, or scan the Mac screen.");
            return;
        }
        try {
            PairQr qr=PairQr.parse(text,System.currentTimeMillis()/1000);
            prepareKey(qr.publicKey);
            invite=qr;
            host=qr.host;
            fallback="";
            pairing=true;
            startPage();
        } catch (PairQr.Stale e) {
            qrProblem("Check the time","Show a fresh QR code in Codes on your Mac. Each code lasts 90 seconds. Check the time on both devices.");
        } catch (IOException e) {
            qrProblem("Check the QR code","In Codes on your Mac, choose Pair with QR Code, then Show pairing QR.");
        } catch (Exception e) {
            qrProblem("Can’t prepare pairing","Check for updates on both devices and try pairing again.");
        }
    }

    private void qrProblem(String title,String message) {
        clearQr();
        pairing=false;
        ui.begin(false,null);
        ui.symbol(R.drawable.qr,true);
        ui.title(title,message);
        ui.actions("Try again",this::startQr,"Cancel",this::back);
    }

    private void startNearbySetup() {
        if (active) return;
        if (BluetoothMac.permitted(this)) findNearby();
        else requestPermissions(BluetoothMac.PERMISSIONS,3);
    }

    private void findNearby() {
        if (active || isFinishing() || isDestroyed()) return;
        if (discovery!=null) discovery.stop();
        discovery=null;
        cancelNearbyScan();
        if (home) returnHome=true;
        home=usb=pairing=false;
        wireless=true;
        ui.begin(false,null);
        ui.hero();
        ui.title("Looking for your Mac","In Codes on your Mac, choose Settings → Android → Pair over Bluetooth. If a phone is already saved, look under ⋯.");
        ui.waiting();
        ui.actions(null,null,"Cancel",this::back);
        if (!BluetoothMac.available(this)) { nearbyMissing(); return; }
        nearbyScan=new Thread(() -> {
            Thread scan = Thread.currentThread();
            try {
                BluetoothMac.Setup setup=BluetoothMac.findSetup(getApplicationContext());
                runOnUiThread(() -> {
                    if (nearbyScan!=scan || isFinishing() || isDestroyed()) return;
                    nearbyScan=null;
                    try {
                        prepareKey(setup.invite.publicKey);
                        nearbySetup=setup;
                        host=setup.invite.host;
                        fallback="";
                        pairing=true;
                        startPage();
                    } catch (Exception e) { nearbyMissing(); }
                });
            } catch (Exception ignored) {
                runOnUiThread(() -> {
                    if (nearbyScan==scan && !isFinishing() && !isDestroyed()) nearbyMissing();
                });
            }
        },"Codes Bluetooth setup");
        nearbyScan.start();
    }

    private void nearbyMissing() {
        cancelNearbyScan();
        ui.begin(false,null);
        ui.symbol(R.drawable.bluetooth,true);
        ui.title("Can’t find your Mac",BluetoothMac.permitted(this) ?
            "Turn on Bluetooth on both devices and open Pair over Bluetooth in Codes on your Mac." :
            "Allow Nearby devices for Codes Share in Android settings, or pair over Wi-Fi instead.");
        ui.actions("Try again",this::startNearbySetup,"Cancel",this::back);
    }

    private void findMac() {
        if (active) return;
        cancelNearbyScan();
        usb = false;
        if (discovery != null) discovery.stop();
        if (home) returnHome = true;
        home = false;
        discovery = new MacDiscovery(this, new MacDiscovery.UI() {
            @Override public void show(String[] devices) {
                ui.begin(false,ShareActivity.this::help);
                ui.hero();
                if (devices.length == 0) {
                    ui.title("Looking for Macs","In Codes on your Mac, choose Pair over Wi-Fi. Keep both devices on the same Wi-Fi.");
                    ui.waiting();
                } else {
                    ui.title("Choose your Mac","Select the Mac where you started pairing.");
                    for (String name : devices) ui.deviceName(name.substring("Codes – ".length()), () -> {
                        ui.begin(false,null);
                        ui.hero();
                        ui.title("Checking your Mac","Keep Codes open on both devices.");
                        ui.waiting();
                        ui.actions(null,null,"Cancel",ShareActivity.this::back);
                        discovery.resolve(name);
                    });
                }
                ui.actions(null,null,"Cancel",ShareActivity.this::back);
            }
            @Override public void resolved(String resolvedHost, String address, String publicKey) {
                try {
                    prepareKey(publicKey);
                    host = resolvedHost;
                    fallback = address;
                    pairing = true;
                    wireless = true;
                    startPage();
                } catch (Exception e) { failed(); }
            }
            @Override public void failed() {
                ui.begin(false,ShareActivity.this::help);
                ui.symbol(R.drawable.wifi,true);
                ui.title("Can’t find your Mac","Campus Wi-Fi can block nearby devices. Choose Pair with QR Code on your Mac or retry with Pair over Wi-Fi open.");
                ui.actions("Scan QR code",ShareActivity.this::startQr,"Retry Wi-Fi",ShareActivity.this::findMac);
            }
        });
        discovery.start();
    }

    private void prepareKey(String mac) throws Exception {
        KeyPairGenerator gen = KeyPairGenerator.getInstance("EC");
        gen.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair pair = gen.generateKeyPair();
        publicKey = pair.getPublic().getEncoded();
        PublicKey peer = KeyFactory.getInstance("EC").generatePublic(
            new X509EncodedKeySpec(Base64.getUrlDecoder().decode(mac)));
        KeyAgreement agree = KeyAgreement.getInstance("ECDH");
        agree.init(pair.getPrivate());
        agree.doPhase(peer, true);
        byte[] raw = MessageDigest.getInstance("SHA-256").digest(agree.generateSecret());
        key = new SecretKeySpec(raw, "AES");
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(raw);
        fingerprint = String.format(java.util.Locale.US, "%02X%02X %02X%02X", digest[0], digest[1], digest[2], digest[3]);
    }

    private void startPage() {
        if (pairing) {
            boolean replace = prefs.contains("host");
            ui.begin(false,null);
            ui.hero();
            ui.title(replace ? "Replace your Mac?" : "Connect this Mac?",
                "Only continue if you started setup on this Mac. " +
                (invite!=null ? "This enables internet sharing and may use mobile data. Codes are end-to-end encrypted. The Cloudflare relay can see IP addresses and timing. " :
                    usb ? "Keep the USB cable connected. " : "") +
                (replace ? "This replaces your current pairing and turns off all sources." :
                    "You’ll choose which sources to enable after pairing."));
            ui.deviceName(macName(),null);
            ui.actions("Connect",this::submit,"Cancel",this::back);
        } else if (code != null) {
            ui.begin(false,null);
            ui.symbol(R.drawable.share,false);
            ui.title("Send to your Mac?", "Only this code will go to " + macName() + ".");
            ui.token(code);
            ui.actions("Send code",this::submit,"Cancel",this::finish);
        } else {
            home = true;
            returnHome = false;
            ui.begin(true,this::manage);
            ui.mac(macName().replace('-', ' '),this::submit);
            ui.connections(this::connections);
            ui.sourceHeader(this::help);
            ui.source(PhoneOffer.SMS,R.drawable.sms,"SMS","New text messages",() -> source(PhoneOffer.SMS,"SMS"));
            ui.source(PhoneOffer.MATCH_SITES,R.drawable.globe,"Match SMS websites","Fill on the exact site",this::siteMatching);
            ui.source(PhoneOffer.WHATSAPP,R.drawable.whatsapp,"WhatsApp","Notification previews",() -> source(PhoneOffer.WHATSAPP,"WhatsApp"));
            ui.source(PhoneOffer.TELEGRAM,R.drawable.telegram,"Telegram","Notification previews",() -> source(PhoneOffer.TELEGRAM,"Telegram"));
            ui.refreshSources();
            ui.manual(this::manual);
        }
    }

    private void connections() {
        if (active || !sameMac()) return;
        boolean nearby=prefs.getBoolean(BluetoothMac.ENABLED,false);
        ui.openSheet(R.drawable.globe,"Connections",
            "Codes tries enabled connections together and sends each request over the first one that responds. Test any connection below.",false);
        if (nearby && BluetoothMac.permitted(this)) {
            ui.sheetAction(R.drawable.bluetooth,"Test Bluetooth",false,() -> submit(MacConnection.Route.BLUETOOTH));
            ui.sheetAction(R.drawable.close,"Turn off Bluetooth sharing",false,() -> {
                if (!sameMac()) return;
                prefs.edit().remove(BluetoothMac.ENABLED).apply();
                PhoneOffer.cancelAll();
                BluetoothMac.clear();
                ui.connection(ShareUi.Connection.PAIRED);
            });
        } else ui.sheetAction(R.drawable.bluetooth,"Enable Bluetooth",false,this::enableBluetooth);
        if (prefs.contains(InternetMac.ENTRY)) {
            ui.sheetAction(R.drawable.globe,"Test internet",false,() -> submit(MacConnection.Route.INTERNET));
            ui.sheetAction(R.drawable.close,"Turn off internet fallback",false,() -> {
                if (!sameMac()) return;
                prefs.edit().remove(InternetMac.ENTRY).apply();
                PhoneOffer.cancelAll();
                ui.connection(ShareUi.Connection.PAIRED);
            });
        } else ui.sheetAction(R.drawable.globe,"Enable internet",false,this::enableInternet);
        ui.sheetAction(R.drawable.wifi,"Test Wi-Fi",false,() -> submit(MacConnection.Route.WIFI));
        if (usb) ui.sheetAction(R.drawable.laptop,"Test USB",false,() -> submit(MacConnection.Route.USB));
    }

    private void enableInternet() {
        ui.openSheet(R.drawable.globe,"Connect from anywhere",
            "Enable Internet in Codes → Settings → Android → ⋯ on the Mac first. Keep Bluetooth, Wi-Fi or USB connected during setup.\n\nCodes Share may try the internet alongside local connections and use mobile data. The relay can see IP addresses and timing. Codes stay end-to-end encrypted.",false);
        ui.confirm("Enable and test",false,() -> {
            if (!sameMac() || active) return;
            active=true;
            getWindow().getDecorView().removeCallbacks(clearTest);
            ui.connection(ShareUi.Connection.CHECKING);
            new Thread(() -> {
                MacConnection.Dial dial=new MacConnection.Dial();
                connection=dial;
                boolean linked=false;
                try (MacConnection.Dial ignored=dial) {
                    if (isFinishing() || isDestroyed()) throw new IOException();
                    MacConnection local=dial.open(this,prefs,key,pairedAlias,host,fallback,usb,false,null);
                    if (isFinishing() || isDestroyed()) throw new IOException();
                    InternetMac.enroll(local,prefs,key,pairedAlias);
                    linked=true;
                } catch (Exception ignored) {
                } finally { connection=null; }
                final boolean ok=linked;
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed()) return;
                    active=false;
                    if (!home || !sameMac()) return;
                    if (ok) submit(MacConnection.Route.INTERNET);
                    else ui.enrollmentFailed(this::enableInternet);
                });
            },"Codes internet setup").start();
        });
    }

    private void enableBluetooth() {
        ui.openSheet(R.drawable.bluetooth,"Connect nearby",
            "On your Mac, open Codes → Settings → Android → ⋯ → Enable Bluetooth. Allow Bluetooth on both devices. Codes Share looks for your paired Mac when you test the connection or have a code to share.",false);
        ui.confirm("Enable and test",false,() -> {
            if (!sameMac()) return;
            if (BluetoothMac.permitted(this)) completeBluetooth();
            else requestPermissions(BluetoothMac.PERMISSIONS,2);
        });
    }

    private void completeBluetooth() {
        if (!home || !sameMac()) return;
        if (!BluetoothMac.permitted(this)) {
            Toast.makeText(this,"Allow Nearby devices to use Bluetooth.",Toast.LENGTH_LONG).show();
            return;
        }
        prefs.edit().putBoolean(BluetoothMac.ENABLED,true).apply();
        submit(MacConnection.Route.BLUETOOTH);
    }

    private void manage() {
        if (active) return;
        ui.openSheet(R.drawable.laptop,macName(),prefs.contains(InternetMac.ENTRY) ?
            "Internet sharing is on. The Mac can receive while it’s awake and Codes is running." : usb ?
            "Use the same Wi-Fi or connect the cable and choose Reconnect USB in Codes on your Mac." :
            "Paired with this phone. Choose Connections to see available routes.",false);
        ui.sheetAction(R.drawable.globe,"Connections",false,this::connections);
        ui.sheetAction(R.drawable.qr,"Scan QR code",false,this::startQr);
        ui.sheetAction(R.drawable.bluetooth,"Pair over Bluetooth",false,this::startNearbySetup);
        ui.sheetAction(R.drawable.wifi,"Pair another Mac",false,this::findMac);
        ui.sheetAction(R.drawable.unlink,"Forget Mac",true,() -> {
            ui.openSheet(R.drawable.unlink,"Forget this Mac?",
                "Codes Share will stop offering codes to " + macName() + ". You’ll need to pair again to reconnect.",true);
            ui.confirm("Forget",true,() -> {
                if (!sameMac()) return;
                if (forget()) { welcome(); }
                else Toast.makeText(this,"Couldn’t remove the pairing. Try again.",Toast.LENGTH_LONG).show();
            });
        });
    }

    private void manual() {
        ui.openSheet(R.drawable.share,"Share a code manually",
            "Select just the code in an app on your phone. Tap Share and choose Codes Share. Check the Mac name, then tap Send code.\n\nOn your Mac, press your Codes shortcut and choose Shared code within 30 seconds.",false);
        ui.confirm("Got it",false,() -> {});
    }

    private void help() {
        ui.openSheet(R.drawable.shield,"How sharing works",
            "Press your Codes shortcut in a verification field on your Mac. Anyone using that Mac can request an offered code for 30 seconds.\n\nOnly the source is announced by default. Messages stay on your phone. Optional SMS matching adds the website and digit count.\n\nKeep Codes running on your Mac. Pair by QR to use the internet when campus Wi-Fi blocks local connections.",false);
        ui.confirm("Got it",false,() -> {});
    }

    private boolean sameMac() {
        if (pairedAlias != null && pairedAlias.equals(prefs.getString("alias", null))) return true;
        finish();
        return false;
    }

    private void siteMatching() {
        if (!sameMac()) return;
        if (prefs.getBoolean(PhoneOffer.MATCH_SITES,false)) {
            prefs.edit().remove(PhoneOffer.MATCH_SITES).apply();
            PhoneOffer.cancel(PhoneOffer.SMS);
            ui.refreshSources();
            return;
        }
        ui.openSheet(R.drawable.globe,"Fill matching SMS codes?",
            "If a text ends with a website and code, Codes Share will include the website and digit count in its offer to " + macName() +
            ".\n\nYour shortcut can request the code on that exact site. Other texts still need a selection. No sender or full message is sent. Requires Codes 0.6.3 or later.",false);
        ui.confirm("Enable matching",false,() -> {
            if (!sameMac() || !PhoneOffer.enabled(this,PhoneOffer.SMS)) return;
            prefs.edit().putBoolean(PhoneOffer.MATCH_SITES,true).apply();
            ui.refreshSources();
        });
    }

    private void source(String id, String label) {
        if (!sameMac()) return;
        boolean sms = PhoneOffer.SMS.equals(id);
        if (PhoneOffer.enabled(this,id)) {
            SharedPreferences.Editor change = prefs.edit().remove(id);
            if (sms) change.remove(PhoneOffer.MATCH_SITES);
            change.apply();
            PhoneOffer.cancel(id);
            ui.refreshSources();
            return;
        }
        boolean settings = sms && prefs.getBoolean("askedForSms",false) &&
            !PhoneOffer.permitted(this,id) && !shouldShowRequestPermissionRationale(android.Manifest.permission.RECEIVE_SMS);
        ui.openSheet(R.drawable.shield,"Use " + label + " codes?",
            (sms ? "Codes Share checks new SMS messages on this phone for sign-in codes. It cannot read your inbox." :
             "Android notification access covers all apps. Codes Share checks only new previews from sources you turn on. Hidden codes stay unavailable.") +
            "\n\nAnyone using " + macName() + " can request each offered code for 30 seconds. No sender, conversation or message text is sent." +
            (settings ? "\n\nIn app settings, choose Permissions → SMS → Allow. Return here when done." : ""),false);
        ui.confirm(settings ? "Open settings" : "Continue",false,() -> {
            if (!sameMac()) return;
            awaiting = id;
            if (PhoneOffer.permitted(this,id)) { finishPermission(); return; }
            if (settings) {
                try {
                    startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        android.net.Uri.fromParts("package",getPackageName(),null)));
                } catch (ActivityNotFoundException | SecurityException ignored) { finishPermission(); }
            } else if (sms) {
                prefs.edit().putBoolean("askedForSms",true).apply();
                requestPermissions(new String[]{android.Manifest.permission.RECEIVE_SMS},1);
            } else {
                ComponentName listener = new ComponentName(this,WhatsAppNotices.class);
                Intent intent = new Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                    .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,listener.flattenToString());
                try { startActivity(intent); }
                catch (ActivityNotFoundException | SecurityException e) {
                    try { startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)); }
                    catch (ActivityNotFoundException | SecurityException ignored) { finishPermission(); }
                }
            }
        });
    }

    private void finishPermission() {
        if (awaiting == null || !home || !sameMac()) return;
        if (PhoneOffer.permitted(this,awaiting)) prefs.edit().putBoolean(awaiting,true).apply();
        else ui.missingAccess(awaiting);
        awaiting = null;
        ui.refreshSources();
    }

    @Override protected void onPause() {
        stopCamera();
        super.onPause();
    }

    @Override protected void onResume() {
        super.onResume();
        if (scanning && !picking) openCamera();
        if (!home || !sameMac()) return;
        if (awaiting != null) finishPermission();
        else ui.refreshSources();
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request==1) finishPermission();
        if (request==2) completeBluetooth();
        if (request==3) findNearby();
        if (request==CAMERA && scanning) openCamera();
    }

    private boolean forget() {
        String old = prefs.getString("alias", null);
        if (!prefs.edit().clear().commit()) return false;
        PhoneOffer.cancelAll();
        BluetoothMac.clear();
        removeKey(old);
        return true;
    }

    private void removeKey(String alias) {
        if (alias == null || !alias.startsWith(ALIAS + ".")) return;
        try {
            KeyStore store = KeyStore.getInstance("AndroidKeyStore");
            store.load(null);
            store.deleteEntry(alias);
        } catch (Exception ignored) {}
    }

    private void save() throws Exception {
        String old = prefs.getString("alias", null);
        String alias = ALIAS + "." + java.util.UUID.randomUUID();
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        store.setEntry(alias, new KeyStore.SecretKeyEntry(key),
            new KeyProtection.Builder(KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
        try {
            SharedPreferences.Editor change=prefs.edit().clear().putString("alias",alias)
                .putString("host",host).putString("ip",fallback)
                .putBoolean(MacRoute.USB_ENABLED,usb).putBoolean(BluetoothMac.ENABLED,nearbySetup!=null);
            SecretKey saved=(SecretKey)store.getKey(alias,null);
            if (invite!=null) {
                if (!PairQr.validTicket(approvedTicket)) throw new IOException();
                change.putString(InternetMac.ENTRY,InternetMac.seal(approvedTicket,saved))
                      .putBoolean(InternetMac.VERIFY,true);
            }
            if (isFinishing() || isDestroyed() || !change.commit()) throw new IOException();
            key=saved;
        } catch (Exception e) {
            removeKey(alias);
            throw e;
        }
        PhoneOffer.cancelAll();
        BluetoothMac.clear();
        removeKey(old);
    }

    private void submit() { submit(null); }

    private void submit(MacConnection.Route only) {
        if (active || (!pairing && !sameMac())) return;
        getWindow().getDecorView().removeCallbacks(checkNewPair);
        active = true;
        final boolean testing = home;
        getWindow().getDecorView().removeCallbacks(clearTest);
        if (testing) ui.connection(ShareUi.Connection.CHECKING);
        else {
            ui.begin(false,null);
            if (pairing) {
                ui.symbol(R.drawable.shield,false);
                ui.title("Check your Mac","Compare these characters with Codes on " + macName() + ". Confirm on your Mac only if they match.");
                ui.token(fingerprint);
            } else {
                ui.symbol(R.drawable.share,false);
                ui.title("Sending code",macName());
                ui.waiting();
            }
            ui.actions(null,null,"Cancel",this::finish);
        }
        new Thread(() -> {
            try {
                MacConnection.Route route = exchange(only);
                if (pairing && !isFinishing() && !isDestroyed()) save();
                runOnUiThread(() -> complete(testing,route,only));
            } catch (Exception e) {
                runOnUiThread(() -> complete(testing,null,only));
            }
        },"Codes connection").start();
    }

    private void complete(boolean testing, MacConnection.Route route, MacConnection.Route only) {
        boolean success = route!=null;
        boolean byCable = route==MacConnection.Route.USB;
        if (isFinishing() || isDestroyed()) return;
        active = false;
        if (testing) {
            if (!home || !sameMac()) return;
            if (success) ui.connection(byCable ? ShareUi.Connection.USB :
                route==MacConnection.Route.INTERNET ? ShareUi.Connection.INTERNET :
                route==MacConnection.Route.BLUETOOTH ? ShareUi.Connection.BLUETOOTH : ShareUi.Connection.OK);
            else ui.failed(only,() -> submit(only));
            if (success) getWindow().getDecorView().postDelayed(clearTest,10000);
            return;
        }
        if (pairing && success) {
            // Go straight to the source switches. The QR exchange used a
            // temporary channel, so verify the saved route once it's ready.
            boolean byQr = invite != null;
            clearQr();
            pairing = wireless = false;
            nearbySetup = null;
            discovery = null;
            pairedAlias = prefs.getString("alias",null);
            startPage();
            if (byQr) {
                ui.connection(ShareUi.Connection.CHECKING);
                getWindow().getDecorView().postDelayed(checkNewPair,1000);
            } else {
                ui.connection(byCable ? ShareUi.Connection.USB :
                    route == MacConnection.Route.BLUETOOTH ? ShareUi.Connection.BLUETOOTH : ShareUi.Connection.OK);
                getWindow().getDecorView().postDelayed(clearTest,10000);
            }
            return;
        }
        ui.begin(false,null);
        if (!success) {
            if (invite!=null) {
                clearQr();
                pairing=false;
                ui.symbol(R.drawable.qr,true);
                ui.title("Pairing stopped","Check that both devices are online. Show a fresh QR code in Codes on your Mac and scan it again.");
                ui.actions("Scan again",this::startQr,"Cancel",this::back);
                return;
            }
            if (nearbySetup!=null) { pairing=false; nearbyMissing(); return; }
            ui.symbol(R.drawable.wifi,true);
            ui.title("Couldn’t connect",!pairing ?
                "Check that your Mac is awake and receiving. Open Connections in Codes Share to test the link." :
                usb ? "Check your cable and keep Codes open. If you unplugged your phone, restart USB setup on your Mac." :
                "Keep Pair over Wi-Fi open on your Mac. If this network blocks nearby devices, pair with a QR code.");
            if (pairing && usb) ui.actions("Done",this::finish,null,null);
            else ui.actions("Try again",pairing ? this::findMac : this::submit,"Cancel",this::back);
        } else {
            ui.symbol(R.drawable.check,false);
            ui.title("Sent to your Mac","Use your Codes shortcut and choose Shared code, or click Copy on your Mac.");
            ui.actions("Done",this::finish,null,null);
        }
    }

    private MacConnection.Route exchange(MacConnection.Route only) throws Exception {
        MacConnection.Dial dial=new MacConnection.Dial();
        connection=dial;
        try (MacConnection.Dial ignored=dial) {
            if (isFinishing() || isDestroyed()) throw new IOException();
            MacConnection s=invite!=null && pairing ? dial.setup(getApplicationContext(),invite) :
                nearbySetup!=null && pairing ? dial.setup(nearbySetup) :
                dial.open(this,prefs,key,pairedAlias,host,fallback,usb,pairing,
                pairing && usb ? MacConnection.Route.USB : only);
            if (isFinishing() || isDestroyed() || (!pairing && !pairedAlias.equals(prefs.getString("alias",null))))
                throw new IOException();
            PhoneOffer.send(s,key,s.challenge,pairing ? encode(publicKey) : "-",pairing ? (invite==null ? "pair" : "pair " + invite.proof) :
                code == null ? "test" : CodeText.numeric(code) ? code : "share " + code);
            s.expires(pairing ? (s.route==MacConnection.Route.WIFI ? 65000 : 130000) : 6000);
            if (pairing && invite!=null) {
                approvedTicket=InternetMac.receive(s,key);
                if (!PairQr.validTicket(approvedTicket) || invite.ticket.equals(approvedTicket)) throw new IOException();
            } else {
                PhoneOffer.expect(s.in,key,s.challenge,"OK");
                if (!pairing) s.acknowledged();
            }
            if (s.ip!=null) {
                fallback=s.ip;
                if (!pairing && pairedAlias.equals(prefs.getString("alias",null))) prefs.edit().putString("ip",fallback).apply();
            }
            return s.route;
        } finally { connection=null; }
    }

    @Override protected void onDestroy() {
        getWindow().getDecorView().removeCallbacks(clearTest);
        getWindow().getDecorView().removeCallbacks(checkNewPair);
        ui.dismiss();
        stopCamera();
        cancelNearbyScan();
        if (discovery != null) discovery.stop();
        MacConnection.Dial dial = connection;
        if (dial!=null) new Thread(dial::close,"Cancel connection").start();
        super.onDestroy();
    }
}
