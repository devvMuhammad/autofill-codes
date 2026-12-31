# Build and test Codes

[← Back to Codes](../README.md)

## Prerequisites

| Component | Requirements |
| --- | --- |
| Mac | macOS 13 or later, Swift 5.9 or later and a code signing identity with a team identifier |
| Java | A JDK with `javac` and `keytool` on your path |
| Android SDK | Platform 35, Build Tools 37.0.0 and Platform Tools with `adb` |

The default Android SDK directory is `~/Library/Android/sdk`. Set `ANDROID_HOME` to change it, `BUILD_TOOLS` to select another installed Build Tools version or `ADB_PATH` to choose an `adb` binary.

Both builds bundle [dumbpipe 0.40.3](https://github.com/n0-computer/dumbpipe/releases/tag/v0.40.3) for legacy internet pairings. [transport.sh](../share/transport.sh) downloads and verifies SHA-256 pinned archives at build time, then caches them in `share/.build/transport`. The app needs no downloads to start sharing. The APK includes arm64-v8a and x86_64 helpers. See [LICENSE.dumbpipe](../LICENSE.dumbpipe).

New enrollments use the built-in Mac WebSocket client and OkHttp on Android. [libraries.sh](../share/libraries.sh) verifies SHA-256 pins for ZXing, OkHttp, Okio and Kotlin before compilation. The Android build includes their licenses and runs parser, encryption and input validation tests. See [the edge service](../relay/README.md) for deployment, the wire format and relay checks.

## Beta packages

Run `./mac/make-app.sh --beta` from the repository root with the signing identity and Android tools described above. The Android download QR uses the tag `v<version>-beta.1` by default. For another tag, export `RELEASE_TAG` before building and keep it set through final packaging.

- **Mac** — `Codes-<version>-macOS.zip` extracts directly to the universal `Codes.app`. The app contains the guide, icon and acknowledgements.
- **Android** — `CodesShare-<version>.apk` is the optional signed companion. Its version comes from the Android manifest.
- **Checksums** — `SHA256SUMS.txt` covers both downloads in `mac/build/`.

The beta supports QR pairing over the internet and local pairing over Bluetooth or Wi-Fi. USB tooling stays on the build Mac. The packager verifies the two architectures, signatures, Android package version, download URL and single-app ZIP layout. No account data, app preferences or private keys are packaged.

This script does not notarize or publish the app. A development signature may cause a warning or block on other Macs. See [Apple’s guidance](https://support.apple.com/en-us/102445).

### Signing the public beta

The [0.10.0 beta 1 release](https://github.com/devvMuhammad/autofill-codes/releases/tag/v0.10.0-beta.1) follows the Developer ID distribution process used by [0.8.3 beta 2](https://github.com/devvMuhammad/autofill-codes/releases/tag/v0.8.3-beta.2). Keep the personal installation separate.

1. Use the universal Mac build. Enable the hardened runtime on both `CodesTransport` and `Codes`. Sign the helper first. The app needs the Apple Events entitlement for browser matching and Mail, and the camera entitlement for QR scanning.
2. Use Xcode’s **Developer ID** distribution method to sign with secure timestamps and submit the Mac app to [Apple’s notary service](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). With a signed-in developer account, Xcode can use [cloud-managed signing](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/).
3. After acceptance, export the app with its ticket attached. Run `./mac/package-beta.sh /path/to/Notarized/Codes.app mac/build/CodesShare-<version>.apk /path/to/final` using the Android version in the APK filename.
4. Extract the final ZIP on a Mac. Run `codesign --verify --deep --strict --all-architectures Codes.app`, `xcrun stapler validate Codes.app` and `spctl --assess --type execute --verbose=2 Codes.app`. Confirm that Gatekeeper reports **Notarized Developer ID**. Use the signed installer test below with the preceding release. Publish the ZIP, APK and checksums from the final directory under the same tag the app uses for its download QR.

## Install and update

From the repository root, run the following commands for a signed local installation.

```sh
cd mac
./test.sh
./install.sh
```

The installer builds the app, installs it in `~/Applications/Codes.app` and opens it. It will leave a running copy alone. For a build without installation, run `./make-app.sh`. This produces `build/Codes.app` and a private, versioned ZIP for the build Mac’s architecture. The bundle includes Codes Share and the local copy of `adb`. It does not install anything on your phone. The build is for personal use. Review SDK redistribution rights and notarization requirements before distributing any package.

**Installing a download** — Open the unzipped `Codes.app` and choose **Install & Open**. This copies Codes into your user Applications folder. The original download stays in place. If you choose **Run Here**, keep the app in place so the shortcut and permissions can keep working.

**Updating a running copy** — Open the newly downloaded `Codes.app` and choose **Update & Open**. Alternatively, click the gear in Settings and choose **Preferences → Install update…** (in 0.9.0, **Settings → Advanced → Install update…**). Select the newer `Codes.app`. Codes verifies the signature and installed app’s signing requirement, checks for a higher three-part version and verifies the staged copy before swapping the two folders. The app restarts after the swap. There is no background release check or external update service.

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
| `./test.sh --live-picker` | Imports sample accounts, dispatches the shortcut inside the test process and checks search and Return on a private pasteboard. Add `--from-settings` to repeat with the import window in front and automatic paste on. Leave the foreground app unchanged during the check. |
| `./test.sh --fields` | Native form with a private pasteboard. Tests single and split fields, mixed-case input, Tab and click offers, focus changes, auto-advance, fixed cells, rejected and partial input, expiry and Escape. Requires Accessibility for the test process. |
| `./test.sh --web-fields` | Offline WebKit forms with a private pasteboard. Tests single and split fields with digits, letters and hyphens, and checks that chat, editor, search, password, voucher, card security and ambiguous inputs leave the pasteboard and form alone. Requires Accessibility for the test process. |
| `./test.sh --benchmark` | Optimized Swift build, median and p95 local timings with up to 2,000 generated accounts. Excludes real apps, network time and user input. |
| `./test.sh --install-check /path/to/old/Codes.app /path/to/new/Codes.app` | Disposable install, Finder icon, download QR decoding, modification rejection, signed upgrade, backup and downgrade rejection using two signed versions |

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
# Also run the QR test on a dedicated AVD named CodesEdge.
python3 share/test-emulator.py --qr
python3 share/test-emulator.py --welcome
```

The integration test pairs only `emulator-5572`, checks that USB works, removes and reconnects the cable route without replacing the pairing, then verifies that forgetting it releases the port. It shares numeric and mixed-case selections, runs the companion update flow and opts into SMS in the emulator. It injects synthetic sign-in messages and a discount text that must be ignored. Before enabling website matching the Mac waits 12 seconds, requests the digits through the picker’s request path and rejects a second retrieval. After enabling matching, the next offer must resolve for the correct HTTPS host. The Mac uses in-memory test credentials and never changes the general clipboard.

The screens check opens the WhatsApp and Telegram permission screens on a freshly paired emulator, backs out and cancels Wi-Fi discovery. The wireless check requires local Bonjour support in the emulator network. It compares both pairing codes before saving a temporary pairing. Neither check requires a live messaging account.

Run the welcome check last. It forgets the test pairing on the disposable emulator and verifies all three pairing buttons immediately, after relaunch and after cancelling Wi-Fi discovery.

The internet check uses disposable credentials and adds internet access to a local test pairing. The working local connection should win first. A loopback fixture then gives a fast but invalid challenge. It must receive no request and the relay must win. Finally the check removes the local route and verifies a manual share and a synthetic SMS request over the relay.

For the QR check, use a clean AVD named `CodesEdge` on port 5572 with the signed APK installed. The check clears only Codes Share data on this AVD, turns Bluetooth off and requires the USB route to be absent. It renders a temporary Mac QR, selects it through DocumentsUI, compares both fingerprints and exercises a manual share and an SMS offer through the public relay. The Mac fixture uses a dummy local hostname and a different, loopback-only listener.

- Add `--repeat` for seven synthetic SMS exchanges with median delivery and retrieval times.
- Add `--cold` to verify the saved pairing after relaunch. The test puts the emulator screen to sleep, releases the cached process, injects a text and waits 18 seconds after the first offer to request the code.
- Use `--qr --upgrade` with Codes Share 1.9.0 installed and `TEST_APK` set to the absolute path of the new signed APK. The check pairs with the older app and enables SMS before upgrading. It verifies the saved pairing and source choice on relaunch.
- Add `--camera` to open the viewfinder before image import. This checks camera startup and image decoding separately.
- For the Camera2 scan path use `--virtual-scene` with `-camera-back virtualscene`. Aim the virtual camera at the wall poster first. With the Toren1BD scene, a working physical model position in meters is `(-2.307, 1.10, 2.718)` and rotation in degrees is `(17, -150, 8.5)`. Check that the chair clears the bottom of the QR. The test replaces the poster with the temporary QR and resets it afterward. A real device check is still useful for autofocus, display glare and manufacturer power policies.

Run `./mac/test.sh --edge` for the live Mac-only integration check. It uses synthetic credentials and tests the five pairing sheet layouts, setup proof rejection, approval, retiring the QR room, cancellation, failure to save a replacement, automatic recovery from socket loss, pause, resume and forget. These network checks need internet access.

For a hardware check, use two devices with Bluetooth and choose **Connections → Test Bluetooth** on Android with the USB cable disconnected. A normal **Test connection** may succeed over another route.

## Diagnostics

Operational events go to `~/Library/Logs/Codes-status.log`. Fill entries include time spent reading the field and the elapsed time at delivery, including user selection and any wait for a fresh code. A pasted result means Codes observed the expected field length. The site decides whether the code is valid. Other outcomes include a short reason when available. Keep message content, sign-in links, account names, codes and enrollment images out of issue reports.

For a Gmail shortcut with no cached match, `mail lookup` measures time from the keypress to a match or timeout. A match can come from any eligible source. The `mail refresh` and `mail watch` events measure the inbox commands and parsing for a batch containing a code or link. They exclude the time spent waiting for a notification and ending IDLE. Codes reuses the authenticated session for read-only checks during the lookup, then resumes background watching.
