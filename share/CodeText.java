package app.codes.share;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Keep the sign-in grammar aligned with Otp.swift via tests/verification.tsv. */
final class CodeText {
    private static final Pattern CANDIDATE = Pattern.compile(
        "(?<![A-Za-z0-9_+$€£¥₹/.,@=%-])(?:G-[0-9]{6}|[0-9]{3}[ -][0-9]{3}|" +
        "(?=[a-zA-Z-]{0,8}[0-9])(?:[A-Za-z0-9]{2,4}-[A-Za-z0-9]{2,4}|[A-Za-z0-9]{4,8})|[A-Z]{5,8})(?![A-Za-z0-9_%/@-]|" +
        "[.,][0-9])");
    private static final Pattern CUE = Pattern.compile(
        "(?i)\\b(?:otp(?: code)?|passcode|(?:verification|security|authentication|log[ -]?in|sign[ -]?in|confirmation|" +
        "access|one[ -]time|single[ -]use|2fa|two[ -]factor|temporary|launch)[ -](?:code|pin|password|passcode)|" +
        "your (?:[\\p{L}0-9._-]{1,24} )?(?:code|pin)|(?:enter|use) (?:this|the|the following) code to (?:continue|verify|" +
        "log in|sign in|finish signing in)|code (?:to (?:verify|sign in|log in)|for [\\p{L}0-9._-]{2,24})|" +
        "c[oó]digo de verifica(?:ci[oó]n|ção)|code de v[ée]rification|codice di verifica|bestätigungscode|" +
        "anmeldecode)\\b|رمز التحقق|تصدیقی کوڈ|کوڈ|验证码|驗證碼|校验码|动态码|認証コード|確認コード|인증(?:번호|코드)|(?:सत्यापन कोड|ओटीपी)");
    private static final Pattern LEFT = Pattern.compile(
        "(?i)^\\s*\\)?\\s*(?:(?:is|es|est|lautet|é|è|هو|الخاص بك هو|は(?:次のとおりです)?|는|입니다|(?:for|to) (?:your )?(?:log[ -]?in|" +
        "sign[ -]?in|[a-z0-9._-]{2,24})(?: is)?)\\s*)?[:：#*=\"“‘(\\[–—-]*\\s*$");
    private static final Pattern RIGHT = Pattern.compile(
        "(?i)^\\s+(?:is|as|es|est|ist)\\s+(?:(?:your|the|tu|votre|ihr) )?(?:[\\p{L}0-9._-]{1,24} )?$");
    private static final Pattern ACTION = Pattern.compile(
        "(?i)^\\s+to (?:log[ -]?in|sign[ -]?in|verify (?:your |the )?(?:account|device|identity|email|number|phone))\\b");
    private static final Pattern INVALID = Pattern.compile(
        "(?i)\\b(?:(?:discount|promo(?:tion(?:al)?)?|coupon|voucher|gift|referral|invitation|shipping|delivery|" +
        "pick[ -]?up|collection|parcel|order|postal|zip|area|country|source|qr|backup|recovery|product|invoice|card|" +
        "cvv) (?:[a-z-]+ )?(?:code|otp|pin)|(?:code|otp|pin) for (?:your )?(?:delivery|order|pickup)|(?:previous|" +
        "expired|old|last) (?:[a-z-]+ )?(?:code|otp|pin)|request (?:was |has been )?cancelled|no longer valid|" +
        "code has (?:already )?been used|[0-9]{1,3}% off|(?:enter|use) (?:this |your |the )?code at checkout|" +
        "at checkout|tell (?:the |your )?driver|share with (?:the |your )?driver|coupon|promo code)\\b");
    private static final Pattern PREFIX = Pattern.compile(
        "(?i)(?:[0-9][ -]|\\b(?:rs\\.?|inr|pkr|usd|gbp|eur|amount|balance|card|ref|order|phone|ends? in|ending in|call|" +
        "(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.? +[0-9]{1,2},?)[: ]*)$");
    private static final Pattern SUFFIX = Pattern.compile(
        "(?i)^(?:[ -][0-9]|\\s+(?:(?:is |has |was )?(?:expired|revoked|invalid|cancelled)|is no longer valid)\\b)");
    private static final Pattern ALTERNATIVE = Pattern.compile(
        "(?i)^\\s*(?:[,;/]|,?\\s*(?:or|and|ou|oder|o|یا|或))\\s*(?:use\\s+)?(?:code\\s*[:=]?\\s*)?$");
    private static final Pattern DIRECTION_MARKS = Pattern.compile("[\\u200e\\u200f\\u202a-\\u202e\\u2066-\\u2069]");
    private static final Pattern SITE_LINE = Pattern.compile(
        "(?:\\A|\\n)@((?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,63}) #([0-9]{4,8})\\r?\\n?\\z");

    // Only the exact final WebOTP line is eligible for user-enabled site
    // matching. An ordinary URL or sender name cannot authorize a fill.
    static String smsSite(String text, String digits) {
        if (text == null || digits == null || text.length() > 2048 || text.indexOf('@') < 0) return null;
        Matcher match = SITE_LINE.matcher(text);
        if (!match.find() || !digits.equals(match.group(2)) || match.group(1).length() > 120) return null;
        String domain = match.group(1).toLowerCase(java.util.Locale.ROOT);
        if (domain.contains("xn--") || text.substring(0, match.start()).contains(" #")) return null;
        return domain;
    }

    static String previewSource(String app, boolean summary, long ageMillis) {
        if (summary || ageMillis < -5000 || ageMillis > 30000) return null;
        if ("com.whatsapp".equals(app) || "com.whatsapp.w4b".equals(app)) return "whatsapp";
        if ("org.telegram.messenger".equals(app) || "org.telegram.messenger.web".equals(app)
                || "org.thunderdog.challegram".equals(app)) return "telegram";
        return null;
    }

    private static final Pattern DIGITS = Pattern.compile("[0-9]{4,8}");
    private static final Pattern GROUPED = Pattern.compile("[0-9]{3}[ -][0-9]{3}");
    private static final Pattern UPPERCASE = Pattern.compile("[A-Z]{5,8}");
    private static final Pattern LETTER_CODE = Pattern.compile("[A-Za-z0-9]{4,8}|[A-Za-z0-9]{2,4}-[A-Za-z0-9]{2,4}");
    private static final Pattern INSTRUCTION = Pattern.compile(
        "READY|VALID|INVALID|ENABLED|INACTIVE|RECEIVED|UPDATED|CHANGED|PLEASE|NEVER|EXPIRED|BELOW|ENTER|LOGIN|CLICK|TOKEN|CODES|SHARE|VERIFY|EMAIL|RESET|SECURE|ACCESS|NUMBER|SENT|AGAIN|REQUEST|REQUIRED|PENDING");

    static boolean numeric(String value) { return DIGITS.matcher(value).matches(); }

    /** Selected text is one code only. Never send surrounding message text. */
    static String selected(CharSequence raw) {
        if (raw == null || raw.length() > 16) return null;
        String token = raw.toString().trim();
        if (numeric(token)) return token;
        if (token.length() == 8 && token.startsWith("G-") && numeric(token.substring(2))) return token.substring(2);
        if (GROUPED.matcher(token).matches()) return token.substring(0, 3) + token.substring(4);
        if (!LETTER_CODE.matcher(token).matches()) return null;
        boolean digit = false, letter = false;
        for (int i = 0; i < token.length(); ++i) {
            digit |= Character.isDigit(token.charAt(i));
            letter |= Character.isLetter(token.charAt(i));
        }
        if (digit && letter) return token;
        if (UPPERCASE.matcher(token).matches() && !INSTRUCTION.matcher(token).matches()) return token;
        return null;
    }

    private static boolean matches(Pattern rule, String text, int start, int end) {
        return rule.matcher(text).region(start, end).find();
    }

    static String extract(String text) {
        if (text == null || text.length() > 2048) return null;
        text = DIRECTION_MARKS.matcher(text).replaceAll("");
        StringBuilder normalized = null;
        for (int i = 0; i < text.length(); ++i) {
            char c = text.charAt(i);
            if (c <= 127 || !Character.isDigit(c)) continue;
            if (normalized == null) normalized = new StringBuilder(text);
            normalized.setCharAt(i, (char)('0' + Character.digit(c, 10)));
        }
        if (normalized != null) text = normalized.toString();
        Matcher cue = CUE.matcher(text);
        boolean labeled = cue.find();
        if ((!labeled && !text.toLowerCase(java.util.Locale.ROOT).contains(" to ")) || INVALID.matcher(text).find()) return null;
        Matcher values = CANDIDATE.matcher(text);
        String code = null, previous = null;
        int before = -100, after = labeled ? cue.start() : Integer.MAX_VALUE, lastEnd = 0;
        while (values.find()) {
            int start = values.start(), end = values.end();
            String token = selected(values.group());
            if (token == null) continue;
            while (after < start) {
                before = cue.end();
                after = cue.find() ? cue.start() : Integer.MAX_VALUE;
            }
            boolean connected = (before <= start && start-before <= 64 && matches(LEFT, text, before, start))
                || (after >= end && after-end <= 48 && matches(RIGHT, text, end, after))
                || matches(ACTION, text, end, Math.min(end+64, text.length()));
            if (previous != null && !previous.equals(token) && start-lastEnd <= 20 &&
                    (connected || previous.equals(code)) && matches(ALTERNATIVE, text, lastEnd, start)) return null;
            previous = token;
            lastEnd = end;
            if (!connected || matches(PREFIX, text, Math.max(0, start-48), start)
                    || matches(SUFFIX, text, end, Math.min(end+40, text.length()))) continue;
            if (code != null && !token.equals(code)) return null;
            code = token;
        }
        return code;
    }
}
