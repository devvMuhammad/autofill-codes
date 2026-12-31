package app.codes.share;

import java.io.IOException;
import java.security.*;
import java.util.Base64;
import java.nio.charset.StandardCharsets;
import javax.crypto.*;
import javax.crypto.spec.SecretKeySpec;

public class PairQrTest {
    private static final long NOW = 1790000000;
    private static void reject(String input) throws Exception {
        try { PairQr.parse(input,NOW); throw new AssertionError("Invalid QR accepted"); }
        catch (IOException expected) {}
    }
    public static void main(String[] args) throws Exception {
        Base64.Encoder encoder = Base64.getUrlEncoder().withoutPadding();
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new java.security.spec.ECGenParameterSpec("secp256r1"));
        String pub = encoder.encodeToString(generator.generateKeyPair().getPublic().getEncoded());
        String token = encoder.encodeToString(new byte[16]);
        String ticket = "codes1." + "a".repeat(64);
        String qr = String.join(":","codes","pair","1","My-Mac",Long.toString(NOW+90),pub,ticket,token);
        PairQr invite = PairQr.parse(qr,NOW);
        if (!"My-Mac.local".equals(invite.host) || !pub.equals(invite.publicKey) || !token.equals(invite.proof) ||
            !ticket.equals(invite.ticket)) throw new AssertionError("Wrong pairing information");
        for (String invalid : new String[]{null, "", "https://example.net", qr+"\n", qr+":", qr+"=", qr+"x".repeat(100),
                qr.replace("pair:1","pair:2"),qr.replace("My-Mac","test.local"),qr.replace("My-Mac","127.0.0.1"),
                qr.replace(pub,encoder.encodeToString(new byte[91])),qr.replace(ticket,"endpoint"+"a".repeat(64)),
                qr.replace(ticket,"wss://evil.invalid"),qr.replace(ticket,ticket.toUpperCase()),
                qr.replace(Long.toString(NOW+90),Long.toString(NOW)),qr.replace(Long.toString(NOW+90),Long.toString(NOW+121)),
                qr.substring(0,qr.length()-1)+"B"}) reject(invalid);
        SecretKey key = new SecretKeySpec(new byte[32],"AES");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,key);
        cipher.updateAAD("Codes route proof v1".getBytes(StandardCharsets.US_ASCII));
        byte[] proof = new byte[32];
        System.arraycopy(cipher.getIV(),0,proof,0,12);
        System.arraycopy(cipher.doFinal("mac1".getBytes(StandardCharsets.US_ASCII)),0,proof,12,20);
        MacRoute.verify(key,proof);
        proof[0]^=1;
        try { MacRoute.verify(key,proof); throw new AssertionError("Unverified Mac"); }
        catch (GeneralSecurityException expected) {}
        System.out.println("QR validation and route authentication passed");
    }
}
