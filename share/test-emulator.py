"""Integration test for the disposable Android emulator on port 5572 only."""
import os
from pathlib import Path
import re
import subprocess
import time
import xml.etree.ElementTree as ET

os.chdir(Path(__file__).resolve().parents[1] / "mac")
adb = os.environ.get("TEST_ADB", "/opt/homebrew/bin/adb")


def emulator(*args):
    return subprocess.check_output(
        [adb, "-s", "emulator-5572", *args], timeout=15, text=True
    )


def click(label, expected):
    until = time.monotonic() + 40
    while time.monotonic() < until:
        raw = emulator("exec-out", "uiautomator", "dump", "/dev/tty")
        if "</hierarchy>" not in raw:
            time.sleep(0.5)
            continue
        tree = ET.fromstring(raw[:raw.index("</hierarchy>") + len("</hierarchy>")])
        nodes = [node for node in tree.iter("node") if node.get("package") == "app.codes.share"]
        if not any(expected in node.get("text", "") for node in nodes):
            time.sleep(0.5)
            continue
        for node in nodes:
            if node.get("text", "").lower() == label.lower() and node.get("clickable") == "true":
                x, y, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
                emulator("shell", "input", "tap", str((x + x2) // 2), str((y + y2) // 2))
                return
    raise TimeoutError("Missing Codes Share screen for " + label)


if emulator("shell", "getprop", "ro.kernel.qemu").strip() != "1":
    raise RuntimeError("The test requires an Android emulator.")
emulator("shell", "input", "keyevent", "KEYCODE_WAKEUP")
emulator("shell", "wm", "dismiss-keyguard")
test = subprocess.Popen([".build/Tests", "--share-emulator"], stdout=subprocess.PIPE, text=True)
try:
    click("Connect", "Only continue if you started setup")
    # The Swift test reads the phone screen to verify the pairing number.
    # Only one UI Automator session may inspect this emulator at a time.
    for status in test.stdout:
        if not status.startswith("Emulator confirm"):
            print(status, end="", flush=True)
        if status.strip() == "Emulator success":
            break
    else:
        raise RuntimeError("Pairing failed before confirmation.")
    click("Done", "Connected")
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity", "-a", "android.intent.action.MAIN")
    click("Test connection", "Ready to share")
    click("Done", "Connection works")
    emulator("shell", "am", "start", "-W", "-n", "app.codes.share/.ShareActivity",
             "-a", "android.intent.action.SEND", "-t", "text/plain", "--es", "android.intent.extra.TEXT", "123456")
    click("Send code", "123456")
    click("Done", "Sent to your Mac")
    remaining, _ = test.communicate(timeout=10)
    print(remaining, end="")
    if test.returncode != 0:
        raise RuntimeError("Mac integration check failed.")
finally:
    if test.poll() is None:
        test.terminate()
        test.wait(timeout=10)
