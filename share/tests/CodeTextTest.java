package app.codes.share;

public class CodeTextTest {
    private static void test(String input, String expected) {
        if (!java.util.Objects.equals(CodeText.extract(input), expected)) throw new AssertionError(input);
    }
    public static void main(String[] args) throws Exception {
        byte[] record = new byte[101];
        record[0]=1;
        record[1]=(byte)193;
        byte[] name="Test-Mac".getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        System.arraycopy(name,0,record,93,name.length);
        MacRoute.Invite setup=MacRoute.invite(record);
        if (setup.port!=193 || !setup.host.equals("Test-Mac.local") ||
            java.util.Base64.getUrlDecoder().decode(setup.publicKey).length!=91) throw new AssertionError("Bluetooth invitation");
        for (int field : new int[]{0,1,93}) {
            byte[] bad=record.clone();
            bad[field]=0;
            try { MacRoute.invite(bad); throw new AssertionError("invalid Bluetooth invitation"); }
            catch (java.io.IOException expected) {}
        }
        String host = "Test-Mac.local", ip = "192.168.10.8";
        if (!MacRoute.addresses(host,ip,true).equals(java.util.List.of("127.0.0.1",ip,host)) ||
            !MacRoute.addresses(host,ip,false).equals(java.util.List.of(ip,host)) ||
            !MacRoute.addresses(host,MacRoute.USB,false).equals(java.util.List.of(host)) ||
            !MacRoute.addresses(host,MacRoute.USB,true).equals(java.util.List.of(MacRoute.USB,host)) ||
            !MacRoute.addresses(host,"",true).equals(java.util.List.of(MacRoute.USB,host)))
            throw new AssertionError("USB and Wi-Fi routing");
        int cases = 0, failures = 0;
        for (String line : java.nio.file.Files.readAllLines(java.nio.file.Path.of("tests/verification.tsv"))) {
            if (line.startsWith("#")) continue;
            String[] fields = line.split("\t", -1);
            String expected = fields[1].equals("-") ? null : fields[1];
            String actual = CodeText.extract(fields[3].replace("\\n", "\n"));
            cases++;
            if (!java.util.Objects.equals(actual, expected)) {
                System.out.println("FAIL Android fixture " + cases + " got " + actual + " expected " + expected);
                failures++;
            }
        }
        if (failures != 0) throw new AssertionError(failures + " extraction failures");
        System.out.println(cases + " shared Android fixtures passed");
        if (!"Hg2-L91".equals(CodeText.selected("Hg2-L91")) ||
                !"123456".equals(CodeText.selected("123 456")) || CodeText.selected("Your code: 12345") != null ||
                CodeText.selected("hello") != null || CodeText.selected("Abc123/4") != null ||
                CodeText.selected("1234\n4567") != null) throw new AssertionError("manual selection");
        test("Your GitHub verification code is 482 913.", "482913");
        test("482-913 is your verification code. Do not share it.", "482913");
        test("G-482913 is your Google verification code", "482913");
        test("Your OTP is 0032. It expires in 10 minutes.", "0032");
        test("Your code is 12345678", "12345678");
        test("123456 is your security code", "123456");
        test("Your authentication code: 123456", "123456");
        test("رمز التحقق 482913", "482913");
        test("Your delivery order 123456 has shipped", null);
        test("verification code 234567 or 456789", null);
        test("Call +1 903 555 1234 for a verification code", null);
        test("pay USD 4000 with OTP 324113", "324113");
        test("The code review starts at 1234", null);
        test("Postal code 12345", null);
        test("Sensitive notification content hidden", null);
        test("OTP 1245678901", null);
        test("OTP 1000.20", null);
        test("123456", null);
        test("Verify your address at 1234 Main St", null);
        test(null, null);
        test("Login code: 03952. Do not give this code to anyone.", "03952");
        test("Telegram code: 05122", null);
        test("Your login code is ٠١٢٣٤٥", "012345");
        test("Your OTP is 111111 or 222222", null);
        test("Your login code: 12345", "12345");
        test("New message", null);
        String text = "Your verification code is 082104.\r\n@Login.Example.org #082104\r\n";
        test(text, "082104");
        if (!"login.example.org".equals(CodeText.smsSite(text, CodeText.extract(text))))
            throw new AssertionError("SMS origin line");
        for (String invalid : new String[] {
            "https://example.org #082104", "@example.org  #082104", "@example.org #082104 @frame.org",
            "@example.org #123456", "@example.org #082104\nFooter", "@example.org:8080 #082104",
            "@example.org.other #082104 #082104", "@example.org #082104\n@other.org #082104",
            "@xn--test.org #082104", "@127.0.0.1 #082104", "@-example.org #082104",
            "@example.org #٠٨٢١٠٤", "@example.org\t#082104", "@example.org #082104\u200e"
        }) {
            if (CodeText.smsSite(invalid, "082104") != null) throw new AssertionError("Invalid SMS origin");
        }
        if (!"whatsapp".equals(CodeText.previewSource("com.whatsapp", false, 20))
            || !"whatsapp".equals(CodeText.previewSource("com.whatsapp.w4b", false, 1200))
            || !"telegram".equals(CodeText.previewSource("org.telegram.messenger", false, 200))
            || !"telegram".equals(CodeText.previewSource("org.telegram.messenger.web", false, 200))
            || !"telegram".equals(CodeText.previewSource("org.thunderdog.challegram", false, 200))
            || CodeText.previewSource("com.whatsapp", true, 200) != null
            || CodeText.previewSource("org.telegram.messenger", true, 200) != null
            || CodeText.previewSource("com.whatsapp", false, 60000) != null
            || CodeText.previewSource("com.whatsapp", false, -60000) != null
            || CodeText.previewSource("org.telegram.messenger.fake", false, 0) != null
            || CodeText.previewSource("com.whatsapp.clone", false, 0) != null) throw new AssertionError("preview scope");
        System.out.println("CodeText PASS");
    }
}
