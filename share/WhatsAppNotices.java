package app.codes.share;

import android.app.Notification;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import java.util.HashMap;
import java.util.Map;

/** Keep the original Android component name to preserve existing grants.
 * Inspect only incoming previews for independently enabled sources. */
public final class WhatsAppNotices extends NotificationListenerService {
    private final Map<String,String> latest = new HashMap<>();

    @Override public void onNotificationPosted(StatusBarNotification notice) {
        Notification notification = notice.getNotification();
        long now = System.currentTimeMillis();
        long timestamp = notification.when > 0 ? notification.when : notice.getPostTime();
        String source = CodeText.previewSource(notice.getPackageName(),
                (notification.flags & Notification.FLAG_GROUP_SUMMARY) != 0, now - timestamp);
        if (source == null || notification.extras == null || !PhoneOffer.enabled(this, source)) return;
        CharSequence preview = notification.extras.getCharSequence(Notification.EXTRA_TEXT);
        if (preview == null || preview.length() > 2048) return;
        String digits = CodeText.extract(preview.toString());
        if (digits == null) return;
        latest.put(source, notice.getKey());
        PhoneOffer.start(this, source, digits, () -> {});
    }

    @Override public void onNotificationRemoved(StatusBarNotification notice) {
        String source = CodeText.previewSource(notice.getPackageName(), false, 0);
        if (source != null && latest.remove(source, notice.getKey())) PhoneOffer.cancel(source);
    }

    @Override public void onListenerDisconnected() {
        latest.clear();
        PhoneOffer.cancel(PhoneOffer.WHATSAPP);
        PhoneOffer.cancel(PhoneOffer.TELEGRAM);
    }
}
