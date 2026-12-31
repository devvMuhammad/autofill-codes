"""Integration test for the disposable Android emulator on port 5572 only."""
import os
from pathlib import Path
import re
import socket
import subprocess
import statistics
import sys
import time
import tempfile
import xml.etree.ElementTree as ET

os.chdir(Path(__file__).resolve().parents[1] / "mac")
adb = os.environ.get("TEST_ADB", "/opt/homebrew/bin/adb")


def emulator(*args):
    return subprocess.check_output(
        [adb, "-s", "emulator-5572", *args], timeout=15, text=True
    )


def click(label, expected, system=False, checked=None, inspect=False):
    """Wait for a screen, then use an accessible action. None only asserts content."""
    until = time.monotonic() + 40
    while time.monotonic() < until:
        raw = emulator("exec-out", "uiautomator", "dump", "/dev/tty")
        if "</hierarchy>" not in raw:
            time.sleep(0.5)
            continue
        tree = ET.fromstring(raw[:raw.index("</hierarchy>") + len("</hierarchy>")])
        nodes = [node for node in tree.iter("node") if node.get("package") == "app.codes.share" or (system and node.get("package", "").endswith("permissioncontroller"))]
        if expected == "Only continue if you started setup":
            for node in nodes:
                if node.get("text") in ("Check the QR code", "Check the time", "Can’t read this image",
                                        "Can’t prepare pairing", "Image picker unavailable"):
                    raise AssertionError(node.get("text"))
        if not any(expected in node.get(k, "") for node in nodes for k in ("text", "content-desc")):
            time.sleep(0.5)
            continue
        if label is None:
            return
        for node in nodes:
            if (any(node.get(k, "").lower() == label.lower() for k in ("text", "content-desc"))
                    and node.get("clickable") == "true"):
                if checked is not None and (node.get("checkable") != "true" or node.get("checked") != str(checked).lower()):
                    raise AssertionError("Unexpected switch state for " + label)
                if inspect:
                    return
                x, y, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
                emulator("shell", "input", "tap", str((x + x2) // 2), str((y + y2) // 2))
                return
    raise TimeoutError("Missing Codes Share screen for " + ("Wi-Fi discovery result" if expected == "Choose your Mac" else label or expected))


def assert_switch(label, value):
    click(label, "Code sources", checked=value, inspect=True)


def enable_test_sms():
    click("SMS", "Code sources", checked=False)
    click("Continue", "new SMS messages")
    if "RECEIVE_SMS: granted=true" not in emulator("shell", "dumpsys", "package", "app.codes.share"):
        click("Allow", "SMS", system=True)
    assert_switch("SMS", True)


def check_route_selection():
    """Run the same action with a valid local peer and a stale address."""
    if "tcp:47853 tcp:47854" not in emulator("reverse", "--list"):
        raise RuntimeError("Missing emulator USB route.")
    click("Test connection", "Code sources")
    click(None, "Connected via USB")
    print("Local connection won with internet enabled", flush=True)
    emulator("reverse", "--remove", "tcp:47853")
    with socket.socket() as stale:
        stale.bind(("127.0.0.1", 0))
        stale.listen(1)
        stale.settimeout(8)
        target = "tcp:" + str(stale.getsockname()[1])
        emulator("reverse", "--no-rebind", "tcp:47853", target)
        try:
            click("Test connection", "Code sources")
            peer, _ = stale.accept()
            with peer:
                # The stale endpoint is quick but can't prove the pairing.
                peer.settimeout(5)
                peer.sendall(bytes(32))
                if peer.recv(1):
                    raise AssertionError("A stale local address received a request")
            click(None, "Connected via internet")
            print("Wrong local peer rejected before sending, relay won", flush=True)
        finally:
            if "tcp:47853 " + target in emulator("reverse", "--list"):
                emulator("reverse", "--remove", "tcp:47853")


def welcome_checks():
    # Only the disposable emulator is allowed to exercise a destructive reset.
    # Start with a paired fixture to cover the transition as well as cold start.
    def launch():
        emulator("shell", "am", "start", "-W", "-f", "0x10008000", "-n",
                 "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")

    def check_choices():
        click("Scan QR code", "Connect your Mac", inspect=True)
        click("Pair over Bluetooth", "Connect your Mac", inspect=True)
        click("Pair over Wi-Fi", "Connect your Mac", inspect=True)

    launch()
    click("Manage Mac", "Code sources")
    click("Forget Mac", "Pair another Mac")
    click("Forget", "Forget this Mac?")
    check_choices()
    print("All three pairing buttons visible after Forget Mac PASS")
    emulator("shell", "am", "force-stop", "app.codes.share")
    launch()
    check_choices()
    click("Pair over Wi-Fi", "Connect your Mac")
    click("Cancel", "Looking for Macs")
    check_choices()
    print("All three pairing buttons visible on launch and after cancel PASS")


def settings_checks():
    # Open Android's real permission screen, then back out without changing it.
    for source in ("WhatsApp", "Telegram"):
        emulator("shell", "am", "start", "-W", "-f", "0x10008000", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
        click(source, "Code sources", checked=False)
        click("Continue", "Android notification access")
        until = time.monotonic() + 15
        while time.monotonic() < until:
            screen = emulator("shell", "dumpsys", "window")
            focus = next((line for line in screen.splitlines() if "mCurrentFocus" in line), "")
            if "com.android.settings" in focus:
                break
            time.sleep(0.25)
        else:
            raise RuntimeError(source + " permission screen unavailable")
        emulator("shell", "input", "keyevent", "KEYCODE_BACK")
        click(source, "Review access below", checked=False, inspect=True)
        click(None, "Tap to review access")
        print(source, "notification permission UI PASS")
    click("Share a code manually", "Code sources")
    click("Got it", "Select just the code")
    click("How sharing works", "Code sources")
    click("Got it", "How sharing works")
    click("Manage Mac", "Code sources")
    click("Forget Mac", "Pair another Mac")
    click("Cancel", "Forget this Mac?")
    click("Manage Mac", "Code sources")
    click("Pair another Mac", "Forget Mac")
    click("Cancel", "Looking for Macs")
    click(None, "Code sources")
    print("Wi-Fi discovery UI PASS")


def choose_qr_image(path):
    # Exercise the actual system picker and the same decoder used by the camera.
    name = "CodesPairing.png"
    target = "/sdcard/Download/" + name
    try:
        emulator("push", path, target)
        emulator("shell", "am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
                 "-d", "file://" + target)
        # Android can finish the scan broadcast before publishing image metadata.
        for _ in range(10):
            rows = emulator("shell", "content", "query", "--uri", "content://media/external/images/media",
                            "--projection", "_display_name:_size:is_pending")
            if any(name in r and f"_size={os.stat(path).st_size}" in r and "is_pending=0" in r
                   for r in rows.splitlines()):
                break
            time.sleep(.25)
        click("Open QR image", "Open QR image")
        print("Waiting for the QR image in DocumentsUI", flush=True)
        until = time.monotonic() + 50
        while time.monotonic() < until:
            raw = emulator("exec-out", "uiautomator", "dump", "/dev/tty")
            if "</hierarchy>" not in raw:
                continue
            tree = ET.fromstring(raw[:raw.index("</hierarchy>") + len("</hierarchy>")])
            nodes = [n for n in tree.iter("node") if n.get("package", "").endswith("documentsui")]
            def tap(item):
                x, y, x2, y2 = map(int, re.findall(r"\d+", item.get("bounds")))
                emulator("shell", "input", "tap", str((x+x2)//2), str((y+y2)//2))
            chosen = next((n for n in nodes if n.get("text", "").startswith(name)
                           or n.get("content-desc", "").startswith(name)), None)
            if chosen is not None:
                tap(chosen)
                print("Selected pairing image", flush=True)
                click(None, "Only continue if you started setup")
                return
            # The Recents provider is sometimes empty even when indexed.
            downloads = next((n for n in nodes if n.get("text") == "Downloads"), None)
            roots = next((n for n in nodes if n.get("content-desc") == "Show roots"), None)
            if downloads is not None and any(n.get("text") == "Open from" for n in nodes):
                tap(downloads)
            elif roots is not None and any(n.get("text") == "Recent" for n in nodes):
                tap(roots)
            time.sleep(.25)
        raise TimeoutError("QR fixture unavailable in DocumentsUI")
    finally:
        emulator("shell", "rm", "-f", target)


qr = "--qr" in sys.argv
scene = "--virtual-scene" in sys.argv
cold = "--cold" in sys.argv
upgrade = "--upgrade" in sys.argv
if (scene or cold or upgrade) and not qr:
    raise RuntimeError("Camera, cold start and upgrade checks require --qr.")
if emulator("shell", "getprop", "ro.kernel.qemu").strip() != "1":
    raise RuntimeError("The test requires an Android emulator.")
if qr and emulator("emu", "avd", "name").splitlines()[0] != "CodesEdge":
    raise RuntimeError("QR testing requires a disposable AVD named CodesEdge.")
if upgrade and "versionName=1.9.0" not in emulator("shell", "dumpsys", "package", "app.codes.share"):
    raise RuntimeError("Install Codes Share 1.9.0 on CodesEdge before the upgrade check.")
emulator("shell", "am", "force-stop", "app.codes.share")
emulator("shell", "input", "keyevent", "KEYCODE_WAKEUP")
emulator("shell", "wm", "dismiss-keyguard")
emulator("shell", "input", "keyevent", "KEYCODE_HOME")
if "--welcome" in sys.argv:
    welcome_checks()
    sys.exit(0)
if "--screens" in sys.argv:
    settings_checks()
    sys.exit(0)
wireless = "--wireless" in sys.argv
internet = qr or "--internet" in sys.argv
if qr:
    if "tcp:47853" in emulator("reverse", "--list"):
        raise RuntimeError("QR test requires no USB forward.")
    if scene:
        emulator("emu", "virtualscene-image", "wall")
    emulator("shell", "svc", "bluetooth", "disable")
    if "Success" not in emulator("shell", "pm", "clear", "app.codes.share"):
        raise RuntimeError("Install the test APK on CodesEdge first.")
    if scene or "--camera" in sys.argv:
        emulator("shell", "pm", "grant", "app.codes.share", "android.permission.CAMERA")
    else:
        emulator("shell", "pm", "revoke", "app.codes.share", "android.permission.CAMERA")
        emulator("shell", "pm", "set-permission-flags", "app.codes.share",
                 "android.permission.CAMERA", "user-set", "user-fixed")
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
    click("Scan QR code", "Connect your Mac")
    if emulator("shell", "settings", "get", "global", "bluetooth_on").strip() != "0":
        raise RuntimeError("Bluetooth must be off")
    fixture = tempfile.TemporaryDirectory()
    os.environ["TEST_QR"] = os.path.join(fixture.name, "qr.png")
command = [".build/Tests", "--share-emulator"] + (["--wireless"] if wireless else [])
if qr:
    command.append("--qr")
elif internet:
    command.append("--internet")
repeat = "--repeat" in sys.argv and internet
if repeat:
    command.append("--repeat")
if cold:
    command.append("--cold")
test = subprocess.Popen(command, stdout=subprocess.PIPE, text=True)
try:
    if qr:
        for status in test.stdout:
            print(status, end="", flush=True)
            if status.strip() == "QR ready":
                break
        else:
            raise RuntimeError("Could not start QR receiver")
        try:
            if scene:
                # The virtual camera must face the wall poster. Exercise
                # Camera2 and the YUV decoder without the document picker.
                emulator("emu", "virtualscene-image", "wall", os.environ["TEST_QR"])
                click(None, "Only continue if you started setup")
                print("Camera QR scan PASS", flush=True)
            else:
                choose_qr_image(os.environ["TEST_QR"])
        finally:
            if scene:
                emulator("emu", "virtualscene-image", "wall")
            fixture.cleanup()
    if wireless:
        for status in test.stdout:
            if status.strip() == "Discovery started":
                break
        else:
            raise RuntimeError("No wireless test receiver")
        name = subprocess.check_output(["scutil", "--get", "LocalHostName"], text=True).strip()
        emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
        click("Manage Mac", "Code sources")
        click("Pair another Mac", "Forget Mac")
        click(name[:48], "Choose your Mac")
    click("Connect", "Only continue if you started setup")
    if wireless:
        result, _ = test.communicate(timeout=70)
        if test.returncode != 0 or "WIRELESS PASS" not in result:
            raise RuntimeError("Wireless pairing failed")
        print("WIRELESS PASS")
        sys.exit(0)
    # The Swift test reads the phone screen to verify the pairing number.
    # Only one UI Automator session may inspect this emulator at a time.
    for status in test.stdout:
        if not status.startswith("Emulator confirm"):
            print(status, end="", flush=True)
        if status.strip() == "Emulator success":
            break
    else:
        raise RuntimeError("Pairing failed before confirmation.")
    if upgrade:
        click("Choose sources", "Connected")
        enable_test_sms()
        apk = os.environ.get("TEST_APK", "../share/.build/CodesShare.apk")
        if "Success" not in emulator("install", "--no-incremental", "-r", apk):
            raise RuntimeError("APK upgrade failed")
        emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
        assert_switch("SMS", True)
        click(None, "1 source on")
        print("Saved Mac and SMS choice survived APK upgrade", flush=True)
    else:
        click(None, "Turn on a source")
        assert_switch("SMS", False)
    if qr and not upgrade:
        click(None, "Connected via internet")
        print("Saved internet connection automatically verified after pairing", flush=True)
    if not qr:
        click("Test connection", "Code sources")
        click(None, "Connected via USB")
        print("USB connection verified", flush=True)
    if internet:
        for status in test.stdout:
            print(status, end="", flush=True)
            if status.strip() == "Internet ready":
                break
        else:
            raise RuntimeError("The test endpoint did not start.")
        if qr:
            assert_switch("SMS", upgrade)
            if cold:
                # The pairing and encrypted ticket must survive a fresh app
                # process. Launch once to clear Android's force-stopped state.
                emulator("shell", "am", "force-stop", "app.codes.share")
                emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity",
                         "-a", "android.intent.action.MAIN")
                assert_switch("SMS", upgrade)
                print("Saved QR pairing restored after relaunch", flush=True)
            click("Test connection", "Code sources")
        else:
            click("Connections", "Code sources")
            click("Enable internet", "Test Wi-Fi")
            click("Enable and test", "Connect from anywhere")
        click(None, "Connected via internet")
        print("Authenticated internet link verified", flush=True)
        if not qr:
            check_route_selection()
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity",
             "-a", "android.intent.action.SEND", "-t", "text/plain", "--es", "android.intent.extra.TEXT", "123456")
    click("Send code", "123456")
    if internet:
        click("Done", "Sent to your Mac")
        if not upgrade:
            enable_test_sms()
        assert_switch("SMS", True)
        click(None, "1 source on")
        emulator("shell", "input", "keyevent", "KEYCODE_HOME")
        if cold:
            emulator("shell", "input", "keyevent", "KEYCODE_SLEEP")
            for _ in range(12):
                # am kill releases the cached process without disabling SMS broadcasts.
                emulator("shell", "am", "kill", "app.codes.share")
                if not emulator("shell", "pidof app.codes.share || true").strip():
                    break
                time.sleep(.5)
            else:
                raise RuntimeError("The Android background process is still alive")
            if "mWakefulness=Asleep" not in emulator("shell", "dumpsys", "power"):
                raise RuntimeError("The screen did not go to sleep")
            print("Cold background SMS test, screen off", flush=True)
        offers, copies = [], []
        for i in range(7 if repeat else 1):
            if i:
                # The previous request just reached the Mac. Let its final
                # acknowledgment reach Android before offering the next SMS.
                time.sleep(.65)
            start = time.monotonic()
            emulator("emu", "sms", "send", "15551234567", f"Your verification code is {74921+i:06d}.")
            for line in test.stdout:
                if line.strip() == "Remote offer observed":
                    offers.append(round((time.monotonic()-start)*1000))
                    print("Emulator SMS injection to observed offer", offers[-1], "ms", flush=True)
                elif line.startswith("Remote copy request to digits"):
                    copies.append(int(line.split()[-2]))
                    print(line, end="", flush=True)
                    break
                elif line.startswith("FAIL"):
                    raise RuntimeError(line.strip())
            else:
                raise RuntimeError("Missing authenticated response")
        result = test.stdout.read()
        test.wait(timeout=35)
        print(result, end="", flush=True)
        if repeat:
            print("Median of 7 requests, SMS injection to offer", statistics.median(offers),
                  "ms, request to digits", statistics.median(copies), "ms", flush=True)
        if test.returncode != 0 or "INTERNET PASS" not in result:
            raise RuntimeError("Automatic internet fallback failed")
        if qr:
            print("QR PAIRING PASS (no USB route, Bluetooth off)")
        sys.exit(0)
    for status in test.stdout:
        print(status, end="", flush=True)
        if status.strip() == "Companion updated":
            break
    else:
        raise RuntimeError("Updating the companion failed.")
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
    click("Test connection", "Code sources")
    click(None, "Connected via USB")
    print("USB reconnection verified", flush=True)
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity",
             "-a", "android.intent.action.SEND", "-t", "text/plain", "--es", "android.intent.extra.TEXT", "Hg2-L91")
    click("Send code", "Hg2-L91")
    click("Done", "Sent to your Mac")
    enable_test_sms()
    emulator("shell", "input", "keyevent", "KEYCODE_HOME")
    # The same template must require manual selection before opting in.
    emulator("emu", "sms", "send", "15551234567", r"Your verification code is 074921.\n@login.example.org #074921")
    for status in test.stdout:
        print(status, end="", flush=True)
        if status.strip() == "SMS selection complete":
            break
    else:
        raise RuntimeError("SMS selection failed.")
    emulator("emu", "sms", "send", "15551234567", "Your discount code is 482913.")
    time.sleep(2)
    if test.poll() is not None:
        raise RuntimeError("Unexpected offer for a discount")
    emulator("emu", "sms", "send", "15551234567", "Your verification code is Xs3-7YZ.")
    for status in test.stdout:
        print(status, end="", flush=True)
        if status.strip() == "SMS letters complete":
            break
    else:
        raise RuntimeError("Letter SMS selection failed.")
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
    click("Match SMS websites", "Code sources", checked=False)
    click("Enable matching", "Fill matching SMS codes")
    assert_switch("Match SMS websites", True)
    emulator("shell", "input", "keyevent", "KEYCODE_HOME")
    emulator("emu", "sms", "send", "15551234567", r"Your verification code is 032193.\n@login.example.org #032193")
    remaining, _ = test.communicate(timeout=40)
    print(remaining, end="")
    if test.returncode != 0:
        raise RuntimeError("Mac integration check failed.")
finally:
    if cold:
        emulator("shell", "input", "keyevent", "KEYCODE_WAKEUP")
    if test.poll() is None:
        test.terminate()
        test.wait(timeout=10)
