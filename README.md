<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/codes.png">
  <img src="docs/images/codes.gif" width="100%" alt="Codes for Mac. The Option, Command and C keys light up, then a six-digit verification code fills in.">
</picture>

<p align="center">
  <strong><a href="https://github.com/devvMuhammad/autofill-codes/releases/download/v0.9.0-beta.1/Codes-0.9.0-macOS.zip">Download for Mac</a></strong>
  &nbsp; · &nbsp;
  <a href="https://github.com/devvMuhammad/autofill-codes/releases/download/v0.9.0-beta.1/CodesShare-1.9.0.apk">Android companion</a>
  &nbsp; · &nbsp;
  <a href="https://github.com/devvMuhammad/autofill-codes/releases/tag/v0.9.0-beta.1">Beta notes &amp; checksums</a>
</p>

**Stay on the sign-in page.** Press <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>C</kbd> in a verification field. Codes finds a matching code from your inbox, authenticator or paired Android phone. One verified match fills directly. If you have two accounts on the same site, you get a choice right beside the field.

**Codes 0.9.0 beta 1** runs on Apple silicon and Intel Macs with macOS 13 or later. The public Mac app is signed with Developer ID and notarized by Apple.

**Using Android 12 or later?** [Pair once by QR code](docs/android.md#pair-with-a-qr-code) with Codes Share 1.9.0. Your phone can use mobile data while your Mac uses campus Wi-Fi. Both devices need internet access for this route, and Bluetooth can stay off. [Download both apps together](https://github.com/devvMuhammad/autofill-codes/releases/download/v0.9.0-beta.1/Codes-0.9.0-Beta.zip).

## Try it without an account

1. Unzip the Mac download, move **Codes.app** to **Applications** and open it.
2. Click the **key** in the menu bar and choose **Settings → Try picker**.
3. Type `vpn` and press <kbd>Return</kbd>. A sample code appears in Settings. The demo leaves your clipboard and accounts alone.

<p align="center">
  <img src="docs/images/inline.png" width="332" alt="The Codes picker with sample email, text and authenticator codes.">
  &nbsp;
  <img src="docs/images/filtered.png" width="332" alt="Typing vpn filters the list to Office VPN.">
  <br>
  <sub>Type to filter &nbsp; · &nbsp; ↑ ↓ to move &nbsp; · &nbsp; Return to choose &nbsp; · &nbsp; Esc to dismiss</sub>
</p>

## Connect a source

Start with one source in **Settings**. For real fills, enable **Automatic paste** and grant Accessibility access. Your browser may also ask for permission to check the active tab.

| Source | Setup |
| --- | --- |
| **Gmail or another IMAP inbox** | **Email → Add**. Enter your address and an app password. [Create a Gmail app password](https://myaccount.google.com/apppasswords) if your account supports it. |
| **Authenticator** | [Scan a setup QR on your Mac](docs/guide.md#add-an-authenticator) or [import from Google Authenticator](docs/guide.md#import-from-google-authenticator). Codes generates these codes offline. |
| **Apple Mail** | Enable **On this Mac → Apple Mail**, keep Mail open and allow Automation when prompted. |
| **iMessage and forwarded texts** | Enable **On this Mac → Messages**. Reading recent incoming texts requires Full Disk Access. |
| **Android 12+** | Install **Codes Share** and [pair with a QR code, Bluetooth or Wi-Fi](docs/android.md). Choose SMS, WhatsApp or Telegram. Hidden notification previews can limit what reaches the Mac. |

## Press once

Click the code field and use <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>C</kbd>. You can change the shortcut in Settings. Existing installs keep their shortcut.

**Still waiting for the email?** You can press the shortcut before it arrives. When Gmail is a possible source, Codes checks the inbox for up to eight seconds and fills as soon as it finds a verified match. Pressing the shortcut again while **Fetching** cancels the lookup.

<p align="center">
  <img src="docs/images/fetching.png" width="208" alt="Fetching. Press Escape to cancel.">
  <img src="docs/images/not-found.png" width="348" alt="Not found. Choose Try again or open search.">
</p>

If the code arrives while **Try again** is visible, a suggestion can appear beside the empty field. Press <kbd>Tab</kbd> to fill or choose. You can also [turn on suggestions before the first shortcut](docs/guide.md#suggest-new-codes-with-tab).

<p align="center">
  <img src="docs/images/tab.png" width="364" alt="A sample Northwind Bank text code with a Tab to fill hint.">
</p>

[Field troubleshooting](docs/guide.md#when-a-field-wont-fill) · [Sign-in links](docs/guide.md#sign-in-links) · [Android setup](docs/android.md) · [Build and test](docs/build.md)

## What stays on your devices

- App passwords, authenticator keys and the Android pairing key live in your Mac’s login Keychain. Anyone using your unlocked Mac can request or generate codes.
- Codes watches connected IMAP inboxes over TLS with read-only access. It checks Apple Mail and Messages on demand. Recent codes stay in memory for up to ten minutes.
- Single-field fills can put a code on the local clipboard for up to a minute. Codes leaves anything you copy afterward alone.
- Android sends a short-lived offer first. The Mac requests the code when you choose it or use the shortcut for a [matching SMS](docs/android.md#match-sms-websites). [QR pairing](docs/android.md#pair-with-a-qr-code) enables internet sharing. Local pairings can [opt in separately](docs/android.md#use-internet-fallback). A relay can see IP addresses and connection activity.

[More about permissions and retention](docs/guide.md#permissions-and-retention)

## Testing the beta

[Report a problem](https://github.com/devvMuhammad/autofill-codes/issues) with your macOS version, browser or app, code source and the status you saw. For a delay, mention whether you pressed the shortcut before or after the message arrived. **Keep codes, account names, QR images, message contents and sign-in links out of public reports.**

## Credits

Thank you to [Bonevane and the Bridge contributors](https://github.com/Bonevane/Bridge). Codes started with a Swift port of Bridge’s parser for telling verification codes apart from dates, amounts and phone numbers. We also adapted its tests, Keychain integration and packaging code.

[Attribution](NOTICE) · [Bridge license](LICENSE.bridge) · [dumbpipe license](LICENSE.dumbpipe) · [Service artwork](mac/Resources/Brands/SOURCES.txt)
