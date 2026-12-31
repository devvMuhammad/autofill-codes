package app.codes.share;

import android.Manifest;
import android.app.NotificationManager;
import android.content.*;
import android.content.pm.PackageManager;
import android.os.SystemClock;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;

/** A single short-lived, paired session. Only an authenticated user action
 * on the Mac can request the digits. No messages or codes are persisted. */
final class PhoneOffer {
    static final String SMS = "sms", WHATSAPP = "whatsapp", TELEGRAM = "telegram";
    static final String MATCH_SITES = "matchSmsSites";
    private static final Map<String,PhoneOffer> pending = new HashMap<>();
    private final String source, alias, digits, site;
    private final long started = SystemClock.elapsedRealtime();
    private final MacConnection.Dial dial = new MacConnection.Dial();

    private PhoneOffer(String source, String alias, String digits, String site) {
        this.source = source;
        this.alias = alias;
        this.digits = digits;
        this.site = site;
    }

    static boolean permitted(Context c, String source) {
        if (SMS.equals(source)) return c.checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED;
        return (WHATSAPP.equals(source) || TELEGRAM.equals(source)) && c.getSystemService(NotificationManager.class)
            .isNotificationListenerAccessGranted(new ComponentName(c, WhatsAppNotices.class));
    }

    static boolean enabled(Context c, String source) {
        SharedPreferences p = c.getSharedPreferences("link", Context.MODE_PRIVATE);
        return p.contains("alias") && p.getBoolean(source, false) && permitted(c, source);
    }

    static synchronized void cancel(String source) {
        PhoneOffer old = pending.remove(source);
        if (old != null) new Thread(old.dial::close, "Cancel code offer").start();
    }

    static synchronized void cancelAll() {
        EdgeMac.clear();
        cancel(SMS);
        cancel(WHATSAPP);
        cancel(TELEGRAM);
    }

    static void start(Context context, String source, String digits, Runnable connected) {
        start(context, source, digits, null, connected);
    }

    static synchronized void start(Context context, String source, String digits, String site, Runnable connected) {
        Context c = context.getApplicationContext();
        SharedPreferences p = c.getSharedPreferences("link", Context.MODE_PRIVATE);
        String alias = p.getString("alias", null);
        PhoneOffer old = pending.get(source);
        if (alias == null || !enabled(c, source) || (old != null && old.digits.equals(digits))) {
            connected.run();
            return;
        }
        cancel(source);
        String allowedSite = SMS.equals(source) && p.getBoolean(MATCH_SITES, false) ? site : null;
        PhoneOffer next = new PhoneOffer(source, alias, digits, allowedSite);
        pending.put(source, next);
        new Thread(() -> next.exchange(c, p, connected), "Codes offer").start();
    }

    private boolean valid(Context c, SharedPreferences p) {
        synchronized (PhoneOffer.class) {
            return pending.get(source) == this && alias.equals(p.getString("alias", null))
                && (site == null || p.getBoolean(MATCH_SITES, false))
                && SystemClock.elapsedRealtime()-started < 40000 && enabled(c, source);
        }
    }

    private static byte[] ascii(String s) { return s.getBytes(StandardCharsets.US_ASCII); }

    static void send(MacConnection s, SecretKey key, byte[] challenge, String sender, String value) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, key);
        cipher.updateAAD(challenge);
        byte[] sealed = cipher.doFinal(ascii(value));
        ByteArrayOutputStream data = new ByteArrayOutputStream();
        data.write(cipher.getIV());
        data.write(sealed);
        s.out.write(ascii(sender + " " + Base64.getEncoder().encodeToString(data.toByteArray()) + "\n"));
        s.out.flush();
    }

    static void expect(DataInputStream in, SecretKey key, byte[] challenge, String value) throws Exception {
        byte[] iv = new byte[12], reply = new byte[16 + value.length()];
        in.readFully(iv);
        in.readFully(reply);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, iv));
        cipher.updateAAD(challenge);
        if (!MessageDigest.isEqual(ascii(value), cipher.doFinal(reply))) throw new IOException();
    }

    private void exchange(Context c, SharedPreferences p, Runnable connected) {
        try {
            KeyStore store = KeyStore.getInstance("AndroidKeyStore");
            store.load(null);
            SecretKey key = (SecretKey)store.getKey(alias, null);
            // The phone's random token also binds the Copy request to this exact offer.
            byte[] nonce = new byte[16];
            new SecureRandom().nextBytes(nonce);
            String token = Base64.getEncoder().encodeToString(nonce);
            if (!valid(c,p)) return;
            try (MacConnection s = dial.open(c,p,key,alias,p.getString("host",""),p.getString("ip",""),
                                            p.getBoolean(MacRoute.USB_ENABLED,false),false,null)) {
                if (!valid(c,p)) return;
                String offer = site == null ? "offer " + source + " " + token :
                    "site " + token + " " + digits.length() + " " + site;
                send(s,key,s.challenge,"-",offer);
                connected.run();
                connected = null;
                s.expires(32000);
                expect(s.in,key,s.challenge,"copy " + token);
                if (valid(c,p)) {
                    send(s,key,s.challenge,"-",(CodeText.numeric(digits) ? "digits " : "code ") + token + " " + digits);
                    if (s.route==MacConnection.Route.INTERNET || s.route==MacConnection.Route.BLUETOOTH) {
                        s.expires(2500);
                        expect(s.in,key,s.challenge,"OK");
                        s.acknowledged();
                    }
                    if (s.ip != null && !s.ip.equals(p.getString("ip","")) && alias.equals(p.getString("alias",null)))
                        p.edit().putString("ip",s.ip).apply();
                }
            }
        } catch (Exception ignored) {
            // No retries after an offer. The original message stays on the phone.
        } finally {
            if (connected != null) connected.run();
            synchronized (PhoneOffer.class) { if (pending.get(source) == this) pending.remove(source); }
        }
    }
}
