<p align="center">
  <img src="docs/images/cover.webp" width="100%" alt="Codes for Mac. Press Option Command C to fill a verification code. The account picker shows two matching GitHub accounts with countdowns.">
</p>

<p align="center">
  <a href="#get-started"><b>Get started</b></a> &nbsp; · &nbsp;
  <a href="#choose-your-source">Code sources</a> &nbsp; · &nbsp;
  <a href="docs/android.md">Android setup</a> &nbsp; · &nbsp;
  <a href="#privacy">Privacy</a> &nbsp; · &nbsp;
  <a href="https://github.com/Bonevane/Bridge">Made possible by Bridge ↗</a>
</p>

**Codes** is a menu bar app for macOS. Click the verification field and press <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>C</kbd>. Codes looks for a recent email or generates a code from an authenticator account on your Mac.

Signed in to GitHub for both work and home? The picker puts both accounts first. Type `work` and press <kbd>Return</kbd>. If the code has less than five seconds left, Codes waits for the next one.

<p align="center">
  <img src="docs/images/settings.webp" width="49%" alt="Mac settings with a shortcut selector, email, optional Android sharing and automatic paste.">
  <img src="docs/images/search.webp" width="49%" alt="In dark mode, searching for work puts the GitHub account first. A Figma code with four seconds left shows Refresh.">
  <br>
  <sub>Settings in light mode &nbsp;·&nbsp; Account search in dark mode &nbsp;·&nbsp; All accounts and codes shown are fictional.</sub>
</p>

## Get started

This is a **source build** for macOS 13 or later. You’ll need Swift 5.9+, a Mac signing identity and the [build tools](docs/build.md). The full app bundles the Android companion, even if you only use email.

```sh
git clone https://github.com/devvMuhammad/autofill-codes.git
cd autofill-codes/mac
./test.sh
./make-app.sh
open build/Codes.app
```

Open the **key** in the menu bar and choose **Settings**. Press the shortcut there to test it without using a real code. Prefer two keys? Choose <kbd>⌥</kbd> <kbd>V</kbd> or <kbd>⌥</kbd> <kbd>Space</kbd>.

## Choose your source

| Where the code lives | How to use it |
| --- | --- |
| **Email** | Choose **Email → Add**. Connect an IMAP inbox with an app password. For Gmail, use the [app password page](https://myaccount.google.com/apppasswords). |
| **Authenticator on this Mac** | Open **Advanced → Authenticator on this Mac → Add**. Paste a setup key or import a single TOTP enrollment QR image. Codes generates these codes offline. |
| **Android 12+** | [Pair once over USB](docs/android.md). Select the digits on your phone, share them to **Codes Share**, then confirm the destination. On your Mac, press the shortcut to copy and <kbd>⌘</kbd> <kbd>V</kbd> to paste. |

### While signing in

- **One match** · Codes checks the destination again before pasting. Without Accessibility access, use <kbd>⌘</kbd> <kbd>V</kbd> to paste.
- **Several accounts** · Use <kbd>↑</kbd> <kbd>↓</kbd> and <kbd>Return</kbd>, or click an account. Open **Choose an authenticator code…** from the menu bar anytime.
- **Waiting for email** · Press the shortcut again to cancel. Codes skips used messages. Only matching emails from the last three minutes qualify for automatic fill.
- **Email followed by an authenticator prompt** · Press the same shortcut at each step. When Codes recognizes the authenticator prompt, it skips the email.

## Privacy

The Mac stores app passwords, authenticator keys and the Android pairing key in your login Keychain. Codes connects directly to your email provider over IMAP with TLS and checks incoming messages on your Mac. Browser matching can request the active URL. Accessibility lets Codes inspect the focused field and nearby text.

Codes uses the clipboard to paste. It clears its own entry after one minute, on sleep or on normal quit if you haven’t copied something else. Android sharing sends only the digits you select and approve over your local network.

[![Thank you, Bridge. Visit Bonevane’s Bridge project on GitHub.](docs/images/thanks.webp)](https://github.com/Bonevane/Bridge)

**A huge thank-you to [Bonevane](https://github.com/Bonevane) and the [Bridge](https://github.com/Bonevane/Bridge) contributors.** The part of Codes that tells a sign-in code from a date, an amount or a phone number started with Bridge’s Kotlin parser. We ported it to Swift, brought over its test cases and adapted parts of the Mac Keychain and packaging code. That work gave Codes its start.

**[Give Bridge a star ↗](https://github.com/Bonevane/Bridge)**

<sub><a href="NOTICE">Attribution</a> · <a href="LICENSE.bridge">Bridge license</a> · <a href="mac/Resources/Brands/SOURCES.txt">Service artwork</a> · <a href="docs/build.md">Build and test</a></sub>
