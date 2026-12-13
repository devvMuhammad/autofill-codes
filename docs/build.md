# Build and test Codes

[← Back to Codes](../README.md)

## Prerequisites

| Component | What the scripts expect |
| --- | --- |
| Mac | macOS 13 or later, Swift 5.9 or later and a code signing identity |
| Java | A JDK with `javac` and `keytool` on your path |
| Android SDK | Platform 35, Build Tools 35.0.1 and Platform Tools with `adb` |

The default Android SDK directory is `~/Library/Android/sdk`. Set `ANDROID_HOME` to change it, `BUILD_TOOLS` to select another installed Build Tools version or `ADB_PATH` to specify the location of `adb`.

## Build the app

From the repository root, run the following commands.

```sh
cd mac
./test.sh
./make-app.sh
open build/Codes.app
```

The build produces a signed app bundle in `mac/build`. It includes Codes Share and the local copy of `adb`. It does not install anything on your phone. Review redistribution rights for your SDK tools before distributing a packaged build.

The build looks for a Mac signing identity. To choose one explicitly, pass `SIGN_ID` to `make-app.sh`. Keep the identity and bundle identifier stable across upgrades. The script checks the designated requirement against existing builds and keeps the previous bundle if the signature changes.

The Android build creates a signing key the first time it runs. Store the contents of `~/.codes-share-signing` privately and back them up for future updates. Set `CODES_SHARE_KEYS` to use another signing directory. Keep signing keys outside the repository.

## Tests

From `mac/`, run `./test.sh` for the standard suite. Add `--layout` for offscreen settings and picker renders, or `--panel` for typing, selection, dismissal and focus checks in a GUI session. The tests use synthetic accounts and codes.

To exercise both apps, start a disposable Android 12+ emulator on port 5572. Run the following from the repository root with the production app’s Android receiver paused so the test listener can use its port.

```sh
./share/build.sh
./mac/test.sh
TEST_ADB="$(command -v adb)" python3 share/test-emulator.py
```

The integration test targets `emulator-5572`. It checks the pairing confirmation, tests the saved Android key and sends a dummy selection to in-memory Mac storage. It bypasses the clipboard.

## Diagnostics

Operational events go to `~/Library/Logs/Codes-status.log`. When reporting a problem, include the macOS version and which step failed. Keep account names, codes, app passwords, pairing details and enrollment images out of public issues.
