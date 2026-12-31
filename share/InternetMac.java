package app.codes.share;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Store only an encrypted routing ticket. New tickets use the edge relay.
 * Existing opt-ins keep their iroh helper until explicitly replaced. */
final class InternetMac {
    static final String ENTRY="internetTicket", VERIFY="verifyRoute";
    private static final byte[] CONTEXT="Codes encrypted internet ticket v1".getBytes(StandardCharsets.US_ASCII);

    private static String valid(byte[] raw) throws IOException {
        String ticket=new String(raw,StandardCharsets.US_ASCII);
        if (PairQr.validTicket(ticket)) return ticket;
        if (ticket.length()<60 || ticket.length()>900 || !ticket.matches("endpoint[a-z2-7]+")) throw new IOException();
        return ticket;
    }

    private static byte[] decrypt(SecretKey key,byte[] challenge,byte[] frame) throws Exception {
        if (frame.length<88 || frame.length>928) throw new IOException();
        Cipher c=Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE,key,new GCMParameterSpec(128,frame,0,12));
        c.updateAAD(challenge);
        return c.doFinal(frame,12,frame.length-12);
    }

    static void enroll(MacConnection local,SharedPreferences prefs,SecretKey key,String alias) throws Exception {
        if (local.route==MacConnection.Route.INTERNET) throw new IOException();
        local.expires(5000);
        PhoneOffer.send(local,key,local.challenge,"-","internet");
        String ticket=receive(local,key);
        String stored=seal(ticket,key);
        if (!alias.equals(prefs.getString("alias",null)) ||
            !prefs.edit().putString(ENTRY,stored).putBoolean(VERIFY,PairQr.validTicket(ticket)).commit())
            throw new IOException();
    }

    static String receive(MacConnection local,SecretKey key) throws Exception {
        int length=local.in.readUnsignedShort();
        if (length<88 || length>928) throw new IOException();
        byte[] frame=new byte[length];
        local.in.readFully(frame);
        return valid(decrypt(key,local.challenge,frame));
    }

    static String seal(String ticket,SecretKey key) throws Exception {
        byte[] raw=ticket.getBytes(StandardCharsets.US_ASCII);
        valid(raw);
        Cipher c=Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.ENCRYPT_MODE,key);
        c.updateAAD(CONTEXT);
        ByteArrayOutputStream stored=new ByteArrayOutputStream();
        stored.write(c.getIV());
        stored.write(c.doFinal(raw));
        return Base64.getEncoder().encodeToString(stored.toByteArray());
    }

    static MacConnection open(Context c,SharedPreferences prefs,SecretKey key,String alias) throws Exception {
        String encrypted=prefs.getString(ENTRY,null);
        if (encrypted==null || encrypted.length()>1240 || !alias.equals(prefs.getString("alias",null)))
            throw new IOException();
        String ticket=valid(decrypt(key,CONTEXT,Base64.getDecoder().decode(encrypted)));
        if (PairQr.validTicket(ticket)) return EdgeMac.open(c,ticket,alias,encrypted);
        File helper=new File(c.getApplicationInfo().nativeLibraryDir,"libcodes_transport.so");
        if (!helper.canExecute() || Thread.interrupted()) throw new IOException();
        ProcessBuilder builder=new ProcessBuilder(helper.getAbsolutePath(),"connect",ticket);
        // Keep every helper identity ephemeral. Never collect diagnostics,
        // which may contain endpoint identifiers or private key material.
        builder.redirectError(new File("/dev/null"));
        builder.environment().clear();
        builder.environment().put("RUST_LOG","off");
        builder.environment().put("TOKIO_WORKER_THREADS","2");
        Process process=builder.start();
        return MacConnection.internet(process);
    }
}
