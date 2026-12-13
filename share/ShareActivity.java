package app.codes.share;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.security.keystore.*;
import java.util.Base64;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.spec.*;
import java.util.Arrays;
import javax.crypto.*;
import javax.crypto.spec.*;

// No services, notification access, SMS permission or clipboard monitoring.
// Only a single selected number can be sent, from a visible confirmation screen.
public final class ShareActivity extends Activity {
    private static final String ALIAS = "codes.share";
    private SharedPreferences prefs;
    private LinearLayout body;
    private boolean pairing, active;
    private String host, fallback, code, fingerprint;
    private byte[] publicKey;
    private SecretKey key;
    private volatile Socket connection;

    private static byte[] bytes(String s) { return s.getBytes(StandardCharsets.US_ASCII); }
    private static String encode(byte[] b) { return Base64.getEncoder().encodeToString(b); }

    @Override public void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        prefs = getSharedPreferences("link", MODE_PRIVATE);
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        body = new LinearLayout(this);
        body.setPadding(dp(30), dp(44), dp(30), dp(40));
        body.setGravity(Gravity.CENTER_VERTICAL);
        body.setOrientation(LinearLayout.VERTICAL);
        scroll.addView(body);
        setContentView(scroll);
        try {
            Intent i = getIntent();
            pairing = "app.codes.share.PAIR".equals(i.getAction()) && i.getComponent() != null
                && "app.codes.share.UsbSetup".equals(i.getComponent().getClassName());
            if (pairing) {
                host = i.getStringExtra("host");
                fallback = i.getStringExtra("ip");
                if (host == null || !host.matches("[A-Za-z0-9-]{1,63}\\.local") ||
                    fallback == null || !fallback.matches("[0-9.]{7,15}")) throw new IOException();
                prepareKey(i.getStringExtra("mac"));
                startPage();
            } else if (prefs.contains("host")) {
                host = prefs.getString("host", "");
                fallback = prefs.getString("ip", "");
                KeyStore store = KeyStore.getInstance("AndroidKeyStore");
                store.load(null);
                key = (SecretKey)store.getKey(prefs.getString("alias", ""), null);
                if (key == null) throw new IOException();
                if (Intent.ACTION_SEND.equals(i.getAction())) {
                    CharSequence text = i.getCharSequenceExtra(Intent.EXTRA_TEXT);
                    if (text != null && text.length() <= 16) code = text.toString().replace(" ", "").replace("-", "");
                    if (code == null || !code.matches("[0-9]{4,8}")) {
                        page("Select just the digits", "Share a single 4–8 digit code instead of the full message.");
                        button("Done", this::finish);
                        return;
                    }
                }
                startPage();
            } else {
                page("Connect your Mac", "Open Codes settings on your Mac and choose Connect Android. You’ll need a USB data cable once.");
                button("Done", this::finish);
            }
        } catch (Exception e) {
            page("Set up again", "Start a new connection from Codes on your Mac.");
            button("Close", this::finish);
        }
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
            page(prefs.contains("host") ? "Replace your Mac?" : "Connect this Mac?",
                "Only continue if you started setup on this Mac. You’ll confirm a matching text there. Each share needs your approval.");
            text(host.replace(".local",""), 18, true);
            button("Connect", this::submit);
        } else if (code != null) {
            page("Send to your Mac?", host.replace(".local","") + " will receive only these digits.");
            text(code, 36, true);
            button("Send code", this::submit);
        } else {
            page("Ready to share", "Select the digits in a message, then tap Share → Codes Share. Keep both devices on the same Wi-Fi.");
            text(host.replace(".local",""), 18, true);
            button("Test connection", this::submit);
            link("Forget Mac", () -> new AlertDialog.Builder(this).setTitle("Forget this Mac?")
                .setMessage("You’ll need USB to connect again.").setNegativeButton("Cancel", null)
                .setPositiveButton("Forget", (d,w) -> { forget(); finish(); }).show());
            return;
        }
        link("Cancel", this::finish);
    }

    private void forget() {
        String old = prefs.getString("alias", null);
        if (prefs.edit().clear().commit()) removeKey(old);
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
        if (!prefs.edit().putString("alias",alias).putString("host",host).putString("ip",fallback).commit()) {
            removeKey(alias);
            throw new IOException();
        }
        removeKey(old);
    }

    private void submit() {
        if (active) return;
        active = true;
        page(pairing ? "Check your Mac" : "Connecting…", pairing ?
            "Confirm only if this text matches the one in Codes." : "Keep both devices on the same Wi-Fi.");
        if (pairing) text(fingerprint, 32, true);
        link("Cancel", this::finish);
        new Thread(() -> {
            try {
                exchange();
                if (pairing) save();
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed()) return;
                    page(pairing ? "Connected" : code == null ? "Connection works" : "Sent to your Mac",
                        pairing ? "Unplug the cable and turn off USB debugging. Select digits and share to Codes Share over Wi-Fi." :
                        code == null ? "This Mac is ready to receive a code." : "Use your Codes shortcut or click Copy on the Mac, then paste with ⌘V.");
                    button("Done", this::finish);
                });
            } catch (Exception e) {
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed()) return;
                    active = false;
                    page("Couldn’t connect", "Check that Codes is open on the same Wi-Fi and sharing is on. If setup expired, start again on your Mac.");
                    button("Try again", this::startPage);
                    link("Cancel", this::finish);
                });
            }
        }).start();
    }

    private void exchange() throws Exception {
        Socket s = null;
        for (String addr : new String[]{host, fallback}) {
            if (isFinishing() || isDestroyed()) throw new IOException();
            try {
                s = new Socket();
                connection = s;
                s.connect(new InetSocketAddress(addr, 47853), 2400);
                break;
            } catch (IOException e) { if (s != null) s.close(); s = null; }
        }
        if (s == null) throw new IOException();
        try (Socket socket = s) {
            s.setSoTimeout(5000);
            DataInputStream in = new DataInputStream(s.getInputStream());
            byte[] challenge = new byte[32];
            in.readFully(challenge);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, key);
            cipher.updateAAD(challenge);
            byte[] sealed = cipher.doFinal(bytes(pairing ? "pair" : code == null ? "test" : code));
            ByteArrayOutputStream data = new ByteArrayOutputStream();
            data.write(cipher.getIV());
            data.write(sealed);
            String frame = (pairing ? encode(publicKey) : "-") + " " + encode(data.toByteArray()) + "\n";
            s.getOutputStream().write(bytes(frame));
            s.setSoTimeout(pairing ? 65000 : 6000);
            byte[] iv = new byte[12], ack = new byte[18];
            in.readFully(iv);
            in.readFully(ack);
            cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, iv));
            cipher.updateAAD(challenge);
            if (!Arrays.equals(bytes("OK"), cipher.doFinal(ack))) throw new IOException();
        }
    }

    @Override protected void onDestroy() {
        Socket s = connection;
        if (s != null) new Thread(() -> { try { s.close(); } catch (IOException ignored) {} }).start();
        super.onDestroy();
    }
    private int dp(int d) { return Math.round(d * getResources().getDisplayMetrics().density); }
    private void page(String title, String detail) {
        body.removeAllViews();
        text("CODES  /  ANDROID", 13, true).setTextColor(0xff2856bd);
        text(title, 30, true);
        text(detail, 17, false);
    }
    private TextView text(String title, int size, boolean bold) {
        TextView t = new TextView(this);
        t.setText(title); t.setTextSize(size); t.setPadding(0,0,0,dp(16));
        t.setTextColor(bold ? 0xff17203a : 0xff526078);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        body.addView(t);
        return t;
    }
    private void button(String title, Runnable action) {
        Button b = new Button(this);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(0xff2856bd); bg.setCornerRadius(dp(15));
        b.setBackground(bg); b.setTextColor(Color.WHITE);
        b.setText(title); b.setTextSize(17); b.setAllCaps(false);
        b.setFilterTouchesWhenObscured(true);
        b.setOnClickListener(v -> action.run());
        body.addView(b, -1, dp(54));
    }
    private void link(String title, Runnable action) {
        Button b = new Button(this, null, android.R.attr.borderlessButtonStyle);
        b.setText(title); b.setAllCaps(false); b.setTextColor(0xff2856bd);
        b.setOnClickListener(v -> action.run());
        body.addView(b, -1, dp(52));
    }
}
