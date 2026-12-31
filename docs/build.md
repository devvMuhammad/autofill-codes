# Build and test Codes

[← Back to Codes](../README.md)

## Prerequisites

| Component | Requirements |
| --- | --- |
| Mac | macOS 13 or later, Swift 5.9 or later and a code signing identity with a team identifier |
| Java | A JDK with `javac` and `keytool` on your path |
| Android SDK | Platform 35, Build Tools 35.0.1 and Platform Tools with `adb` |

The default Android SDK directory is `~/Library/Android/sdk`. Set `ANDROID_HOME` to change it, `BUILD_TOOLS` to select another installed Build Tools version or `ADB_PATH` to choose an `adb` binary.

Both builds bundle [dumbpipe 0.40.3](https://github.com/n0-computer/dumbpipe/releases/tag/v0.40.3) for optional internet connections. [transport.sh](../share/transport.sh) downloads and verifies SHA-256 pinned archives at build time, then caches them in `share/.build/transport`. The app needs no downloads to start sharing. The APK includes arm64-v8a and x86_64 helpers. See [LICENSE.dumbpipe](../LICENSE.dumbpipe).

## Beta packages

Run `./mac/make-app.sh --beta` from the repository root with the signing identity and Android tools described above. Choose the files to send from `mac/build/`.

- **Mac** — `Codes-<version>-macOS.zip` contains the universal Mac app, a setup guide and acknowledgements.
- **Android** — `CodesShare-<version>.apk` is the optional signed companion. Its version comes from the Android manifest.
- **Both together** — `Codes-<version>-Beta.zip` also includes the APK in the Android folder.

The beta supports Bluetooth and Wi-Fi pairing and optional internet fallback. USB tooling stays on the build Mac. The script extracts both ZIPs, verifies the Mac signatures, compares the bundled APK with the signed original and writes a SHA-256 checksum for the combined archive. No account data, app preferences or private keys are packaged.

This script does not notarize or publish the app. A development signature may cause a warning or block on other Macs. See [Apple’s guidance](https://support.apple.com/en-us/102445).

## Install and update

From the repository root, run the following commands for a signed local installation.

```sh
cd mac
./test.sh
./install.sh
```

The installer builds the app, installs it in `~/Applications/Codes.app` and opens it. It will leave a running copy alone. For a build without installation, run `./make-app.sh`. This produces `build/Codes.app` and a private, versioned ZIP for the build Mac’s architecture. The bundle includes Codes Share and the local copy of `adb`. It does not install anything on your phone. The build is for personal use. Review SDK redistribution rights and notarization requirements before distributing any package.

**Updating a running copy** — Extract the ZIP, then choose **Settings → Advanced → Install update…**. Select the newer `Codes.app`. Codes verifies the signature and installed app’s signing requirement, checks for a higher three-part version and verifies the staged copy before swapping the two folders. The app restarts after the swap. There is no background release check or external update service.

The updater keeps previous apps in `~/Library/Application Support/Codes/Backups/`. For a manual rollback, quit Codes, keep the current bundle somewhere safe and copy the desired backup back as `Codes.app`. The app bundle is separate from Keychain and preferences. Backups contain no account data.

The build looks for a Mac signing identity. Set `SIGN_ID` to select one explicitly. Keep the identity and bundle identifier stable. Set `VERSION` to a higher numeric version for an upgrade. The build compares the designated requirement against existing builds and stops if the requirement changes.

The Android build tests the message and notification filters before packaging. It creates a private signing key the first time it runs. Back up `~/.codes-share-signing` privately for future updates. Set `CODES_SHARE_KEYS` to change the signing directory. Keep signing keys outside the repository.

## Tests

Run the following commands from `mac/`. The suite uses synthetic accounts and messages, a scripted IMAP connection, a temporary SQLite database and private test pasteboards. It never needs a real inbox or a production authenticator key.

| Command | Coverage |
| --- | --- |
| `./test.sh` | Shared verification fixtures, routing, expiry, malformed inputs, IMAP IDLE and fallback, MIME, SMS, link review rules, TOTP vectors, QR import and the phone protocol |
| `./test.sh --layout` | Offscreen status pill, settings, picker and fallback renders in `.build/` |
| `./test.sh --panel` | Live pill positioning, retry, search, Escape, stale actions and dismissal. Also covers picker navigation, selection, resizing, expiry and focus in a GUI session. |
| `./test.sh --live-picker` | Runs just the live picker checks, including expiring offers and the sample picker in Settings. Leave the foreground app unchanged during the check. |
| `./test.sh --fields` | Native form with a private pasteboard. Tests single and split fields, mixed-case input, Tab and click offers, focus changes, auto-advance, fixed cells, rejected and partial input, expiry and Escape. Requires Accessibility for the test process. |
| `./test.sh --web-fields` | Offline WebKit forms with a private pasteboard. Tests single and split fields with digits, letters and hyphens, and checks that chat, editor, search, password, voucher, card security and ambiguous inputs leave the pasteboard and form alone. Requires Accessibility for the test process. |
| `./test.sh --benchmark` | Optimized Swift build, median and p95 local timings with up to 2,000 generated accounts. Excludes real apps, network time and user input. |
| `./test.sh --install-check /path/to/old/Codes.app /path/to/new/Codes.app` | Disposable install, modification rejection, signed upgrade, backup and downgrade rejection using two signed versions |

The synthetic cases in [verification.tsv](../share/tests/verification.tsv) run in Swift and in the Java build. Each row has an expected email result, an expected body-only result, a subject and a body. Use a dash for a message that should be ignored. None of these tests need a real account.

To exercise both apps, start a disposable Android 12+ emulator on port 5572. The USB test uses a separate loopback listener on port 47854. Only the optional `--wireless` test needs port 47853 free, so pause Android receiving in the production Mac app for that check. Use the following commands from the repository root.

```sh
./share/build.sh
./mac/test.sh
export TEST_ADB="$(command -v adb)"
python3 share/test-emulator.py
python3 share/test-emulator.py --screens
python3 share/test-emulator.py --wireless
python3 share/test-emulator.py --internet
python3 share/test-emulator.py --welcome
```

The integration test pairs only `emulator-5572`, checks that USB works, removes and reconnects the cable route without replacing the pairing, then verifies that forgetting it releases the port. It shares numeric and mixed-case selections, runs the companion update flow and opts into SMS in the emulator. It injects synthetic sign-in messages and a discount text that must be ignored. Before enabling website matching the Mac waits 12 seconds, requests the digits through the picker’s request path and rejects a second retrieval. After enabling matching, the next offer must resolve for the correct HTTPS host. The Mac uses in-memory test credentials and never changes the general clipboard.

The screens check opens the WhatsApp and Telegram permission screens on a freshly paired emulator, backs out and cancels Wi-Fi discovery. The wireless check requires local Bonjour support in the emulator network. It compares both pairing codes before saving a temporary pairing. Neither check requires a live messaging account.

Run the welcome check last. It forgets the test pairing on the disposable emulator and verifies both pairing buttons immediately, after relaunch and after cancelling Wi-Fi discovery.

The internet check uses disposable credentials, enables the transport on the test pair, removes the USB route and verifies a manual share and a synthetic SMS request over iroh. It requires internet access. This check does not force relay use. For a hardware check, use two devices with Bluetooth and choose **Connections → Test Bluetooth** on Android with the USB cable disconnected. A normal **Test connection** may succeed over another route.

## Diagnostics

Operational events go to `~/Library/Logs/Codes-status.log`. Fill entries include time spent reading the field and the elapsed time at delivery, including user selection and any wait for a fresh code. A pasted result means Codes observed the expected field length. The site decides whether the code is valid. Other outcomes include a short reason when available. Keep message content, sign-in links, account names, codes and enrollment images out of issue reports.

For a Gmail shortcut with no cached match, `mail lookup` measures time from the keypress to a match or timeout. A match can come from any eligible source. The `mail refresh` and `mail watch` events measure the inbox commands and parsing for a batch containing a code or link. They exclude the time spent waiting for a notification and ending IDLE. Codes reuses the authenticated session for read-only checks during the lookup, then resumes background watching.
