# Get Android codes on your Mac

[← Back to Codes](../README.md)

This guide covers Codes 0.10.0 and [Codes Share 1.10.0](https://github.com/devvMuhammad/autofill-codes/releases/download/v0.10.0-beta.1/CodesShare-1.10.0.apk) on Android 12 or later. You can get the APK from the Mac app during pairing. To update, install the new APK from the same signer over the existing app. Uninstalling removes your saved pairing.

## Pair with a QR code

Use this on campus or guest Wi-Fi. Each device needs internet access to the relay, even if they are beside each other. The phone can also use mobile data. Bluetooth can stay off, and the devices can be on different networks.

1. In **Codes → Settings → Android**, choose **Pair with QR Code**. If a phone is already saved, look under **⋯**.
2. **Get the app.** Use your phone’s regular camera to open the first QR and download the APK from GitHub. Open the download and follow Android’s installation prompts. Check the source before [allowing installation](https://support.google.com/android/answer/9457058?hl=en). Already have Codes Share? Skip this QR.
3. **Pair your devices.** Open Codes Share and tap **Scan QR code**. On the Mac, read the internet sharing notice and click **Show pairing QR**. Scan this new, private QR with Codes Share. You can also choose **Open QR image**. Delete any saved copy after use.
4. Check the Mac name and tap **Connect**. Compare all eight characters on both devices. Click **They match** on the Mac only if they agree. Cancel an unexpected request. The private QR expires after 90 seconds, including the comparison.
5. **Choose your sources.** Codes Share tests the saved internet connection automatically and opens the dashboard. Turn on the sources you want. Request a new code and use the shortcut shown on your Mac. To check the route again later, choose **Connections → Test internet**.

Pairing by QR enables internet sharing on both devices. With Codes running and your Mac awake, the Mac stays connected to the relay. The phone connects on demand and can reuse a successful connection for up to 45 seconds between requests. The setup address stops working after confirmation. The phone receives a separate address inside the encrypted response. Canceling before approval keeps the old pairing. Confirming a replacement disconnects the previous phone and resets source choices.

For local-only sharing, choose Bluetooth or Wi-Fi under **⋯** on the Mac and select the same method in Codes Share. If you already have a working local connection, you can [add internet sharing](#use-internet-fallback) without replacing the pairing.

## Pair over Bluetooth

Use Bluetooth when the devices are nearby, including on campus or guest Wi-Fi. You can leave both devices on their usual networks. No USB cable or internet connection is required.

1. Choose **Codes → Settings → Android → ⋯ → Pair over Bluetooth…** on the Mac.
2. Tap **Pair over Bluetooth** in Codes Share. Allow Bluetooth on the Mac and Nearby devices on Android. The Mac shares a temporary public key for up to 90 seconds.
3. Check the Mac name and tap **Connect**. Compare the characters on both screens. Click **They match** on the Mac only if they agree. Cancel an unexpected prompt.
4. Choose your sources and tap **Test connection**. For a Bluetooth-only check, use **Connections → Test Bluetooth**.

**Only see Find a Mac?** Install the latest Codes Share APK over the old version. The welcome screen after **Forget Mac** has the same three choices as a new install. Older Mac builds put them under **Connect**.

**Already paired over Wi-Fi or USB?** Keep the pairing. Choose **Settings → Android → ⋯ → Enable Bluetooth…** on the Mac, then **Connections → Enable Bluetooth → Enable and test** on the phone. Allow the requested permissions. You can now unplug and check for **Connected via Bluetooth**.

You can also [pair over Wi-Fi](#pair-over-wi-fi) or [connect over USB](#connect-over-usb) in the personal build.

## Your phone dashboard

<p align="center">
  <img src="images/android-pairing.png" width="247" alt="Codes Share offers Scan QR code first, then Pair over Bluetooth and Pair over Wi-Fi.">
  &nbsp;&nbsp;
  <img src="images/android-home.png" width="247" alt="The dashboard shows an internet connection and the source switches for SMS, WhatsApp and Telegram.">
</p>

**Paired** means your Mac is saved. Tap **Test connection** to check whether it can respond right now. A successful test names the connection that answered. Open **Connections** to test a specific route. The phone tries enabled connections in parallel. It sends each request on a single route.

Tap a row under **Code sources** to turn it on or off. If a permission is missing, tap the affected row to review access. If Android has stopped asking for SMS permission, choose **Open settings → Permissions → SMS**, allow access and return to Codes Share. Use **Share a code manually** to see how to send a single code without enabling a source.

## Fill a field

1. Request a verification code on the website. Click the field on your Mac and press your Codes shortcut. **Fetching** appears if Codes needs to wait. If the lookup times out, you can click **Try again**. If a code arrives while that button is visible, use **Tab** or click the inline row to fill or choose.
2. With [SMS website matching](#match-sms-websites) enabled, a clear match fills in one press. Otherwise select **SMS**, **WhatsApp**, **Telegram** or **Shared code** in the floating picker. Use the arrow keys and **Return**, or click the row.
3. Codes requests the code and checks the field again. If it can’t fill the field, the popup shows the reason and the code. Press **esc** to dismiss it.

You can also click **Copy** in the Mac notification or menu bar. Offers expire after 30 seconds. A new code from the same source replaces the previous offer.

## Match SMS websites

Use Codes 0.6.3 or later on your Mac and Codes Share 1.3 or later on Android. On the phone, enable **SMS**, then tap **Match SMS websites → Enable matching**. This option starts off. It adds the website and digit count to the offer when a text ends with a matching website and code, for example `@login.example.org #082104`.

Press the shortcut on the exact HTTPS website with the code field ready. A single clear match lets Codes request the digits right away. An unrelated website, including another subdomain, cannot use that offer through the picker. A message without the website line still needs a selection. Android may withhold some texts from companion apps.

Click the gear in Mac Settings and turn on **Preferences → Suggest new codes with Tab** to show a matching SMS offer beside a focused, empty field even before you press the shortcut. The number itself stays on Android until you accept.

To stop sharing website information, turn off **Match SMS websites** on the phone. Turning off SMS codes or replacing the pairing also resets this option.

## Pair over Wi-Fi

Use a trusted Wi-Fi network that lets devices communicate with each other.

1. Choose **Codes → Settings → Android → ⋯ → Pair over Wi-Fi…** on the Mac.
2. On the phone, tap **Pair over Wi-Fi**. If you already have a saved Mac, choose **⋯ → Pair another Mac**. Select your Mac and tap **Connect**. The Mac advertises its temporary pairing key for up to 90 seconds.
3. Compare the letters and digits on both screens. Click **They match** on the Mac only if they agree. Cancel if the prompt is unexpected.
4. Turn on the sources you want on your phone and tap **Test connection**.

## Use internet fallback

QR pairing turns this on as part of setup. If you paired locally, it starts off. Follow these steps to add it to an existing pairing. Keep the Mac awake with Codes running and receiving enabled.

1. Test the existing Bluetooth, Wi-Fi or USB connection first.
2. In Mac Settings, choose **Android → ⋯ → Enable Internet…** and confirm. Wait for the Mac to report that it’s ready.
3. On Android, choose **Connections → Enable internet → Enable and test**. The phone gets the connection details over the authenticated local connection. Use **Connections → Test internet** to check this route independently.

With internet enabled, the phone can contact the relay even if another connection wins. This may use mobile data. New enrollments use outgoing secure WebSocket connections on TCP port 443 to `codes-relay.mamjad.dev`. Both sides meet at a [Cloudflare Worker](../relay/README.md) with a separate Durable Object for each Mac. If a network blocks the relay or WebSockets, use an allowed network or a local option. The relay has no queue for offline delivery.

Offers and codes stay end-to-end encrypted. The relay can see routing credentials, IP addresses, message sizes and timing. It has no pairing key. The phone encrypts its routing ticket with a key in Android Keystore. The Mac saves the pairing and internet credentials together in Keychain.

Saved [iroh](https://docs.iroh.computer/deployment/security-privacy) pairings continue to use their existing connection. To switch, update both apps, disable internet sharing on both, then repeat enrollment over a trusted local connection. You can also start a new QR pairing and select your sources again.

To revoke access, choose **Turn Off Internet** on the Mac. Choose **Turn off internet fallback** on the phone to remove the saved connection details. After revoking access on the Mac, repeat the setup on both devices to reconnect.

## Connect over USB

The personal Mac build from 0.7.2 and Codes Share 1.6.1 support pairing and receiving through the cable. This works even if campus or guest Wi-Fi isolates devices. The shareable beta supports QR, Bluetooth and Wi-Fi pairing. USB tooling is included only in the personal Mac build.

1. Connect one unlocked Android phone with a USB data cable. Enable USB debugging in Developer options and approve only a Mac you trust.
2. On the Mac, choose **Settings → Android → ⋯ → Pair over USB…**. To switch an existing Wi-Fi pairing to USB, choose **⋯ → Replace phone by USB…**. Replacing a pairing resets the source switches.
3. Check the phone name, click **Install & Pair** and approve any installation prompt on Android. Codes skips installation when the exact same APK is already on the phone.
4. Tap **Connect** on your phone. Click **They match** on the Mac only if the characters on both screens agree.
5. Tap **Test connection** and look for **Connected via USB**. Choose the sources you want.

Keep the cable connected and debugging enabled while using USB. If Wi-Fi blocks local connections, [enable internet sharing](#use-internet-fallback) before unplugging. When finished, unplug the phone and turn off USB debugging. The pairing stays saved.

To resume USB sharing, reconnect the cable, enable debugging and choose **Settings → Android → ⋯ → Reconnect USB…**. Confirm the phone name and tap **Connections → Test USB** on Android. This keeps your pairing and source switches.

**Updating the app** — Connect the same phone and choose **Settings → Android → ⋯ → Update Codes Share…**. Check the device name and click **Update Codes Share**. A same-signature update preserves the pairing. An APK signed by the same developer can also be installed over the existing app.

## Choose which sources to enable

All three start off. Open Codes Share and enable each one you want.

- **SMS** asks Android to deliver new carrier texts. It checks for likely sign-in codes on the phone. Codes Share 1.4 and Codes 0.7.0 also support codes with letters. Website matching is limited to 4–8 digits. It has no inbox-reading permission. RCS, messages Android withholds and texts received before setup may be unavailable.
- **WhatsApp** checks new WhatsApp and WhatsApp Business notification previews.
- **Telegram** checks new Telegram and Telegram X notification previews.

WhatsApp and Telegram share Android’s notification access permission. That system permission covers notifications from all apps. Codes Share uses separate switches and only checks enabled apps’ new previews. Group summaries, old notifications and missing previews are ignored. If Android or a chat app hides a code, the companion cannot retrieve it. See [platform limitations and related tools](prior-art.md#why-some-codes-still-require-the-phone).

Anyone using your unlocked paired Mac can request an offered code. Codes Share sends no sender or conversation history. The code travels over the authenticated, encrypted connection after a selection or a shortcut request for a matching SMS. Check that you requested the code before using it. To stop a source, turn it off in Codes Share. You can also revoke the corresponding Android permission. Replacing the paired Mac resets the switches.

## Share a code yourself

Select a single code with 4–8 letters or digits. Keep the original case. Tap **Share → Codes Share**, confirm the destination and choose **Send code**. On the Mac, press your shortcut and choose **Shared code**. The encrypted code goes to the paired Mac and stays available for 30 seconds. Whole messages are rejected.

## Connection help

- **QR expired** — Check automatic date and time on both devices. Show a fresh code on the Mac, scan it and confirm before the timer ends.
- **Internet unavailable** — Make sure both devices have completed any campus sign-in page and can reach the internet. Check **Connections → Test internet** on the phone and the Android status in Mac settings. A green local connection test alone does not test the relay.
- **Can’t find the Mac** — Check macOS Local Network permission and open **Pair over Wi-Fi** on the Mac before tapping **Pair over Wi-Fi**. Discovery uses Bonjour for up to 90 seconds.
- **Campus or guest Wi-Fi** — Even with the same Wi-Fi name, the network can block local discovery or direct communication. Use [QR pairing](#pair-with-a-qr-code) or [Bluetooth](#pair-over-bluetooth). Keep the existing pairing when changing networks.
- **Bluetooth fails** — Check that Bluetooth is on, Codes has Bluetooth permission on the Mac and Codes Share has Nearby devices permission on Android. For a saved pairing use **Connections → Test Bluetooth**. For a new pairing reopen the 90-second setup window on the Mac.
- **No USB phone** — Check the cable, unlock the phone, and disconnect other USB phones.
- **Connection interrupted** — The Mac reconnects automatically. The phone tries enabled connections on its next request. If an offer expires or Android stops the app, share the code manually or request a new code. A changed Mac hostname affects local Wi-Fi discovery. Internet sharing keeps its saved address.
- **Pause or remove** — Use the Android switch in Mac settings to pause receiving. Choose **Forget phone…** on the Mac and **⋯ → Forget Mac** in Codes Share to remove both saved pairing keys.
