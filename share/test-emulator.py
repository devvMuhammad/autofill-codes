"""Integration test for the disposable Android emulator on port 5572 only."""
import os
from pathlib import Path
import re
import subprocess
import sys
import time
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


def welcome_checks():
    # Only the disposable emulator is allowed to exercise a destructive reset.
    # Start with a paired fixture to cover the transition as well as cold start.
    def launch():
        emulator("shell", "am", "start", "-W", "-f", "0x10008000", "-n",
                 "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")

    def check_choices():
        click("Pair over Bluetooth", "Connect your Mac", inspect=True)
        click("Pair over Wi-Fi", "Connect your Mac", inspect=True)

    launch()
    click("Manage Mac", "Code sources")
    click("Forget Mac", "Pair another Mac")
    click("Forget", "Forget this Mac?")
    check_choices()
    print("Both pairing buttons visible after Forget Mac PASS")
    emulator("shell", "am", "force-stop", "app.codes.share")
    launch()
    check_choices()
    click("Pair over Wi-Fi", "Connect your Mac")
    click("Cancel", "Looking for Macs")
    check_choices()
    print("Both pairing buttons visible on launch and after cancel PASS")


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
        click(source, "Permission needed", checked=False, inspect=True)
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


if emulator("shell", "getprop", "ro.kernel.qemu").strip() != "1":
    raise RuntimeError("The test requires an Android emulator.")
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
internet = "--internet" in sys.argv
command = [".build/Tests", "--share-emulator"] + (["--wireless"] if wireless else [])
if internet:
    command.append("--internet")
test = subprocess.Popen(command, stdout=subprocess.PIPE, text=True)
try:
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
    click("Choose sources", "Connected")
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
        click("Connections", "Code sources")
        click("Enable internet", "Test Wi-Fi")
        click("Enable and test", "Connect from anywhere")
        click(None, "Connected via internet")
        print("Authenticated internet link verified", flush=True)
        if "tcp:47853 tcp:47854" not in emulator("reverse", "--list"):
            raise RuntimeError("Missing emulator USB route.")
        emulator("reverse", "--remove", "tcp:47853")
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity",
             "-a", "android.intent.action.SEND", "-t", "text/plain", "--es", "android.intent.extra.TEXT", "123456")
    click("Send code", "123456")
    if internet:
        click("Done", "Sent to your Mac")
        click("SMS", "Code sources", checked=False)
        click("Continue", "new SMS messages")
        if "RECEIVE_SMS: granted=true" not in emulator("shell", "dumpsys", "package", "app.codes.share"):
            click("Allow", "SMS", system=True)
        assert_switch("SMS", True)
        emulator("shell", "input", "keyevent", "KEYCODE_HOME")
        emulator("emu", "sms", "send", "15551234567", "Your verification code is 074921.")
        result, _ = test.communicate(timeout=35)
        if test.returncode != 0 or "INTERNET PASS" not in result:
            raise RuntimeError("Automatic internet fallback failed")
        print("INTERNET PASS")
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
    click("SMS", "Code sources", checked=False)
    click("Continue", "new SMS messages")
    if "RECEIVE_SMS: granted=true" not in emulator("shell", "dumpsys", "package", "app.codes.share"):
        click("Allow", "SMS", system=True)
    assert_switch("SMS", True)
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
    if test.poll() is None:
        test.terminate()
        test.wait(timeout=10)
