package app.codes.share;

import android.content.*;
import android.provider.Telephony.Sms.Intents;
import android.telephony.SmsMessage;

public final class NewText extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        if (!Intents.SMS_RECEIVED_ACTION.equals(i.getAction()) || !PhoneOffer.enabled(c, PhoneOffer.SMS)) return;
        SmsMessage[] parts = Intents.getMessagesFromIntent(i);
        if (parts == null) return;
        StringBuilder text = new StringBuilder();
        for (SmsMessage part : parts) {
            if (part == null || part.getMessageBody() == null) return;
            text.append(part.getMessageBody());
        }
        String body = text.toString();
        String digits = CodeText.extract(body);
        if (digits == null) return;
        PendingResult result = goAsync();
        // Don't keep the broadcast running while waiting for the user to click.
        android.os.Handler main = new android.os.Handler(c.getMainLooper());
        java.util.concurrent.atomic.AtomicBoolean finished = new java.util.concurrent.atomic.AtomicBoolean();
        Runnable finish = () -> { if (!finished.getAndSet(true)) result.finish(); };
        main.postDelayed(finish, 7000);
        PhoneOffer.start(c, PhoneOffer.SMS, digits, CodeText.smsSite(body, digits), finish);
    }
}
