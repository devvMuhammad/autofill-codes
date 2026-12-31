package app.codes.share;

import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** USB is a local socket forwarded by the Mac's explicit USB action.
 * Never replace the last working Wi-Fi address with the loopback address. */
final class MacRoute {
    static final int PORT = 47853;
    static final String USB = "127.0.0.1";
    static final String USB_ENABLED = "usb";

    // A pairing advertisement contains only a temporary public key, a local
    // hostname and an LE channel. The Mac still has to confirm a matching pair.
    static final class Invite {
        final int port;
        final String host, publicKey;
        Invite(int port,String host,String publicKey) {
            this.port=port;
            this.host=host;
            this.publicKey=publicKey;
        }
    }
    static Invite invite(byte[] data) throws java.io.IOException {
        if (data==null || data.length<94 || data.length>156 || data[0]!=1 || data[1]==0)
            throw new java.io.IOException();
        String name = new String(data,93,data.length-93,java.nio.charset.StandardCharsets.US_ASCII);
        if (!name.matches("[A-Za-z0-9-]{1,63}")) throw new java.io.IOException();
        String pub = java.util.Base64.getUrlEncoder().withoutPadding()
            .encodeToString(java.util.Arrays.copyOfRange(data,2,93));
        return new Invite(data[1] & 255,name+".local",pub);
    }

    static void verify(SecretKey key,byte[] challenge) throws Exception {
        if (challenge.length!=32) throw new java.io.IOException();
        Cipher c=Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE,key,new GCMParameterSpec(128,challenge,0,12));
        c.updateAAD("Codes route proof v1".getBytes(StandardCharsets.US_ASCII));
        if (!java.security.MessageDigest.isEqual("mac1".getBytes(StandardCharsets.US_ASCII),c.doFinal(challenge,12,20)))
            throw new java.io.IOException();
    }

    static List<String> addresses(String host, String ip, boolean usb) {
        List<String> ordered = new ArrayList<>(3);
        if (usb) ordered.add(USB);
        if (ip != null && !ip.isEmpty() && !USB.equals(ip)) ordered.add(ip);
        if (host != null && !host.isEmpty() && !host.equals(ip) && !USB.equals(host)) ordered.add(host);
        return ordered;
    }
}
