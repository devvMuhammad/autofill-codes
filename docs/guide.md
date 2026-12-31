# Using Codes on your Mac

[Back to Codes](../README.md) · [Android pairing](android.md) · [Install and update](build.md#install-and-update)

## First launch

Open the unzipped **Codes.app** and choose **Install & Open**. Choose **Open at login** if you want the shortcut ready after a restart. Closing Settings leaves Codes in the menu bar. Click the C with three dots and choose **Settings** to return.

The keycaps show your active shortcut. Click them to change it. Codes tries another combination on a fresh install if the first one is taken. If a choice is unavailable, you can still use **Open picker** in Settings or **Search codes** in the menu.

**Automatic paste** starts on. Click **Allow access** and [enable Codes in Accessibility](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac) to let Codes fill other apps. Until then, use the picker to copy and press <kbd>⌘V</kbd> yourself. Turn the switch off any time to keep using copy only.

## Add an authenticator

In **Settings → Authenticator → Import**, choose **Scan with this Mac**, **Paste QR or link**, **Choose a QR image** or **Enter a setup key**. You can press <kbd>⌘V</kbd> on the import screen to paste a QR image or authenticator link. Treat setup keys, links and QR images as credentials.

If a website already shows its setup QR on your Mac, choose **Scan setup QR in this window…** from the Codes menu. Screen Recording permission lets Codes scan the front window once in memory. In a supported picker, choose **Scan a setup QR** or press <kbd>⌘R</kbd>.

Check the site and account before saving. Choose **Save & fill** when a recognized verification field is already visible. Otherwise choose **Save**, click the code field and press the shortcut. A setup QR saved on a verified browser page is associated with that exact host.

## Import from Google Authenticator

1. Choose **Settings → Authenticator → Import → Scan with this Mac** and allow camera access.
2. In Google Authenticator on the phone, choose **Menu → Transfer codes → Export codes** and select accounts. Some versions call these **Transfer accounts → Export accounts**. See [Google’s instructions](https://support.google.com/accounts/answer/1066447?hl=en).
3. Show each QR to the camera. For a multipart export, tap **Next** on the phone and continue until the Mac reports completion.
4. Choose **Open picker** or press the displayed shortcut right on the completion screen. Type a service or account name and press <kbd>Return</kbd> to copy. To fill a site instead, click its verification field and use the shortcut there.

<p align="center">
  <img src="images/copy.png" width="348" alt="The picker after import shows all saved accounts and Return to copy.">
</p>

Codes saves each part as it arrives and skips duplicate keys. If a large export is hard to scan, try smaller batches. Your phone keeps its accounts. To add accounts you set up later, repeat the import or [scan the setup QR on your Mac](#add-an-authenticator).

## Choose the right account

Codes checks the site or recognized app, labels near the field, expected code length and any visible account address. It rechecks the target before pasting. A site may submit its own form once the code is complete.

- **Several matches** — Type part of a name, move with <kbd>↑</kbd> and <kbd>↓</kbd>, then press <kbd>Return</kbd>. **Show all** includes alternatives. When you have multiple sources, the clock shows recent choices and **Auth** shows authenticator accounts. The footer tells you whether a selection fills or copies. The picker closes after 45 seconds.
- **A custom label** — Try the shortcut or choose **Search codes** from the Codes menu. Check the site in the header and choose **Fill once** if available. **Remember site** associates the account with that exact host. Use the link icon under **Authenticator → Manage** to forget the association.
- **Email, then authenticator** — Use the shortcut at each step. Codes skips used codes and older resends. If an authenticator code has less than five seconds left, Codes waits for the next one.
- **Waiting for delivery** — A lookup with Gmail checks for up to eight seconds. Other sources wait up to four seconds. Cancel with <kbd>Esc</kbd> or the shortcut. After **Not found**, choose **Try again** or use the magnifying glass to search.

## Suggest new codes with Tab

<p align="center">
  <img src="images/tab.png" width="364" alt="A sample text code with a Tab to fill hint.">
</p>

Click the gear in Settings and turn on **Preferences → Suggest new codes with Tab** to see a suggestion without pressing the shortcut first. This starts off. A new IMAP message or [website-matched Android SMS](android.md#match-sms-websites) can trigger a check of the focused field. Codes needs a unique match, verified destination and empty field. Android keeps the digits until you accept.

A late arrival can also show this row while **Try again** is visible. **Tab to choose** opens the picker. If another app owns Tab, click the row instead. Typing, switching apps or pressing <kbd>Esc</kbd> dismisses it. The row releases Tab after at most ten seconds.

## When a field won't fill

<p align="center">
  <img src="images/fallback.png" width="348" alt="Codes explains that the field stayed empty and shows a manual paste option with a sample code.">
</p>

- **A picker opens instead of filling** — In Settings, a chat, an editor or an unrecognized field, the shortcut opens a copy picker. Nothing is copied until you choose. To fill directly, check **Automatic paste**, click the verification field and try again.
- **The shortcut does nothing** — Open Codes from Applications, then check the keycaps in Settings. If another app took the combination, click the keycaps to change it. Try **Open picker** after importing, or **Try a sample** on a fresh install. If Keychain is locked, choose **Unlock** in Settings.
- **Copy only** — A browser may hide the page origin or field from Accessibility. Check the site and account before pasting. Dynamic forms and embedded frames may need manual entry.
- **The form ignores paste** — Codes checks character counts without reading the field contents. If the same field stays empty, it tries typing once. A partial or uncertain fill can show the code for up to 15 seconds. Check the field before pressing <kbd>⌘V</kbd>. Expiry or an app switch hides the popup sooner.
- **Separate boxes** — Codes checks that the boxes belong together and follows focus one character at a time. If focus skips ahead, check which characters the form accepted before continuing.
- **Letters and hyphens** — Codes recognizes 4–8 digits or mixed letters and digits, plus some 5–8 letter uppercase codes. It preserves case and keeps a hyphen unless the required length calls for joining the groups. Numeric fields reject letters.

## Sign-in links

Use the shortcut on the requesting page. Select a matching sign-in, verification or password reset link, check the destination and sender domains, then choose **Open**. Opening a link may create a browser tab. Codes can omit redirects, tracking links and unmatched domains. Open only links you requested.

## Permissions and retention

Codes can ask Safari and supported Chromium browsers for the active tab. Other browsers can provide the page URL through Accessibility. An unverified destination can prevent a direct fill.

Connected inboxes use IMAP over TLS. Codes waits for new mail with IMAP IDLE when available. During a Gmail lookup it can refresh the inbox on the same connection. Read-only inbox commands keep the message’s read state intact. **Copy new IMAP codes when they arrive** is optional.

Apple Mail and Messages are optional sources. Codes checks them during a lookup, including while its retry prompt or picker is visible. Leave Mail open and allow Automation when prompted. Full Disk Access gives broad access to the Mac. The Messages integration uses a private database format that can change between macOS releases. Unsupported formats are skipped.

| Item | How long it stays available |
| --- | --- |
| Recent codes | Up to ten minutes in memory. The inline picker uses a three-minute window for email and Messages. |
| Pending links | Three minutes |
| Android offers | Thirty seconds. See [phone permissions and limits](android.md#choose-which-sources-to-enable). |
| Clipboard entry | Up to one minute, or until sleep or a normal quit. Codes only clears its own entry. |

Single-field fills mark the local clipboard entry concealed and transient. Typing into separate boxes can avoid the clipboard. Keep app passwords, setup keys and pairing details private. Anyone using your unlocked Mac can access your codes.
