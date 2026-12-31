package app.codes.share;

import java.io.IOException;
import java.security.*;
import java.security.spec.*;
import java.util.Base64;
import java.util.Arrays;

/** Parse only Codes invitations. A QR is never a URL, IP address or command. */
final class PairQr {
    static final class Stale extends IOException {}
    final String host, publicKey, ticket, proof;
    final long expires;
    private PairQr(String[] fields, long expires) {
        host = fields[3] + ".local";
        publicKey = fields[5];
        ticket = fields[6];
        proof = fields[7];
        this.expires = expires;
    }

    static boolean validTicket(String s) {
        return s != null && s.length() == 71 && s.matches("codes1\\.[0-9a-f]{64}");
    }

    private static byte[] canonical(String text, int length) throws IOException {
        byte[] raw = Base64.getUrlDecoder().decode(text);
        if (raw.length != length || !text.equals(Base64.getUrlEncoder().withoutPadding().encodeToString(raw)))
            throw new IOException();
        return raw;
    }

    static PairQr parse(String text, long now) throws IOException {
        if (text == null || text.length() > 350) throw new IOException();
        String[] parts = text.split(":",-1);
        if (parts.length != 8 || !"codes".equals(parts[0]) || !"pair".equals(parts[1]) || !"1".equals(parts[2])
            || !parts[3].matches("[A-Za-z0-9-]{1,63}") || !parts[4].matches("[0-9]{10}")
            || !validTicket(parts[6])) throw new IOException();
        long expires = Long.parseLong(parts[4]);
        if (expires <= now || expires > now + 120) throw new Stale();
        try {
            canonical(parts[7],16);
            byte[] raw = canonical(parts[5],91);
            PublicKey key = KeyFactory.getInstance("EC").generatePublic(new X509EncodedKeySpec(raw));
            // The canonical P-256 AlgorithmIdentifier followed by an uncompressed point.
            byte[] prefix = Base64.getDecoder().decode("MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE");
            if (!Arrays.equals(raw,key.getEncoded()) ||
                !Arrays.equals(prefix,Arrays.copyOf(raw,prefix.length))) throw new IOException();
        } catch (IllegalArgumentException | GeneralSecurityException e) { throw new IOException(); }
        return new PairQr(parts,expires);
    }
}
