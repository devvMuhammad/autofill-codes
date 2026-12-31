# Which parts of Codes already exist?

Research checked on 21 December 2026. This comparison covers documented behavior in product pages, developer documentation, repositories and store listings. I tested Codes separately. I did not install the competing products, and I would treat claims about universal delivery or speed as unverified.

## The closest matches

| Product | What already exists | What this means for Codes |
| --- | --- | --- |
| [Bridge](https://github.com/Bonevane/Bridge) | The desktop app offers codes from texts and email. A phone helper reads Google Authenticator codes even while the phone is locked, subject to the helper running. | The closest precedent for combining multiple Android sources in one place. Importing the setup keys to the Mac lets Codes work offline, but makes the Mac another device capable of generating those codes. |
| [CodeCatch](https://github.com/ugzv/CodeCatch) | Mac menu bar, Messages, forwarded SMS, direct mail accounts including IMAP, offline codes imported from Bitwarden, keyboard search and optional typing. Also handles sign-in links. | Very close to the Mac workflow. Its documented SMS path uses Messages. Direct pairing with Android and Google Authenticator export import are useful distinctions. |
| [OTP Sync & Autofill](https://chromewebstore.google.com/detail/otp-sync-autofill/cjbiggoggdjefnknjnomggofelonjcon) | Its Chrome listing, updated 22 January 2026, advertises autofill for SMS, WhatsApp and email codes from Android, split inputs and a local history. | Direct precedent for this exact set of incoming messages. The listing does not establish how often WhatsApp previews are readable on current Android versions. |
| [AuthentiCat](https://authenticatapp.com/) | The Mac camera reads Google Authenticator exports, including multi-QR transfers. The original accounts stay on the phone. | Even the camera onboarding flow has a direct precedent. Its ability to scan a setup QR already visible on the Mac would save a step for new accounts. |
| [Hop](https://github.com/Mr-vero/hop) and [Kitbridge](https://github.com/harshkit/kitbridge) | Android and Mac companions with local transport and OTP clipboard features. Both describe new SMS delivery separately from notifications. | Text messages and app notifications need different handling. Clipboard automation alone is already common. |

## Other ways people solve it

- **Built in.** [Apple Passwords](https://support.apple.com/en-gb/guide/passwords/mchl873a6e72/mac) can generate codes from a setup key. [Safari](https://support.apple.com/guide/safari/autofill-security-codes-from-your-iphone-ibrwa4a6c6c6/mac) can suggest codes forwarded by an iPhone. [Google Messages for web](https://support.google.com/messages/answer/7611075?hl=en) lets an Android user read messages on a paired computer.
- **Site-integrated SMS.** [Chrome's cross-device WebOTP documentation](https://developer.chrome.com/docs/identity/cross-device-webotp) describes a domain-bound format and phone approval. It depends on website participation, a compatible SMS and a signed-in Android phone. A general Mac app cannot assume a random code belongs to the active website.
- **Authenticator migration.** [Ente Auth](https://www.ente.photos/help/auth/migration/import) supports Google Authenticator imports and [offline use](https://help-content.ente.io/help/auth/features/offline-mode). [Bitwarden](https://bitwarden.com/help/integrated-authenticator/) combines website credentials with time-based codes. Import is a snapshot. Later changes on one device do not automatically update a separate local copy.
- **Mac-only extraction.** [MessAuto](https://github.com/LeeeSe/MessAuto) watches Messages and Mail. A [May 2025 walkthrough](https://lxb1226.github.io/posts/how-to-use-mess-auto/) describes using it for Mac autofill. [Notiful](https://github.com/ptrinh/Notiful) extracts codes from Mac notifications. Neither approach can extract a code absent from the Mac.
- **General notification sync.** [KDE Connect](https://kdeconnect.kde.org/) mirrors notifications and supports replying to text messages. [SecureOTP](https://f-droid.org/en/packages/com.otpextractor.secureotp/) describes local extraction on Android from multiple sources including WhatsApp. Each addresses one part of the end-to-end problem.

## Why some codes still require the phone

1. **WhatsApp linked devices.** [360dialog's authentication template documentation](https://docs.360dialog.com/partner/messaging/template-messages/authentication-templates) explains that Meta masks covered authentication messages on linked devices. The phone can still receive the original message. [WhatsApp's own sample](https://github.com/WhatsApp/WhatsApp-OTP-Sample-App) is for businesses integrating one-tap verification with their own app. It does not expose a universal inbox for desktop tools.
2. **Phone notification content.** The primary device might display a code in the app but omit it from the notification. [Android 15](https://developer.android.com/about/versions/15/behavior-changes-all) also introduced OTP redaction for untrusted notification listeners. Granting notification access alone does not guarantee readable digits. Muted chats, summaries and hidden previews can all leave Codes with nothing usable.
3. **SMS delivery.** [Android 17](https://developer.android.com/about/versions/17/behavior-changes-all) extends restrictions to WebOTP messages. [Apps targeting Android 17](https://developer.android.com/about/versions/17/behavior-changes-17) also face delays for standard OTP texts, with exceptions. The test here used Android 16. RCS is separate from carrier SMS.
4. **Distribution.** [Google Play's permission policy](https://support.google.com/googleplay/android-developer/answer/10208820?hl=en) lists cross-device synchronization and connected-device companions as possible SMS permission exceptions subject to review. A successful USB installation does not establish Play eligibility.

## Recommendation

The strongest use case is a Mac user with an Android phone who signs into several accounts across different browsers and native apps. The defensible claim is that one Mac app combines direct email, offline authenticator codes and paired Android offers. I found no evidence sufficient to claim it is the first.

Measure how often the phone actually stays in the user's pocket. Test a new SMS, a WhatsApp Business verification, a hidden preview, two accounts for the same site, a resend and an email-then-authenticator login. Count missed and incorrect offers separately. Keep message text, account names and digits out of diagnostics.

Codes now includes current-window QR setup, split-field checks, a field-anchored picker and an optional Tab suggestion. The interaction design draws on the [pAutofill desktop demos](https://www.papamo.dev/autofill). The next useful evidence is how often sites expose enough information for reliable matching. For a service that supports a local authenticator, setting it up once removes the dependency on phone connectivity and notification previews.
