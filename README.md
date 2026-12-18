<div align="center">
  <img src="Docs/Brand/skydive.webp" width="100%" alt="Skydive for iOS — Control your iPhone by voice">
  <br><br>
  <strong>iOS 27</strong> &nbsp; · &nbsp; Swift 6 &nbsp; · &nbsp; SwiftUI &nbsp; · &nbsp; Metal &nbsp; · &nbsp; WebRTC
  <br><br>
  <a href="#first-session">First session</a> &nbsp; · &nbsp;
  <a href="#build-for-iphone">Build for iPhone</a> &nbsp; · &nbsp;
  <a href="#privacy-and-control">Privacy</a> &nbsp; · &nbsp;
  <a href="#inside-the-app">Inside the app</a>
</div>

<br>

> **“Open Spotify and go to Your Library.”**<br>
> **“Keep the music playing and open Calculator.”**

Skydive lets you talk to your iPhone across apps. It shares the screen and microphone with OpenAI, then translates the assistant’s commands into taps, swipes, typing, and Home presses. Once you’ve installed and paired the app, you can unplug the Mac.

> [!NOTE]
> **Unofficial iOS client · v0.22.1 · Build 54**<br>
> This independent project has no affiliation with or endorsement from OpenAI or Apple. It requires a ChatGPT account with Skydive access. The connection is experimental, and service changes can break sign-in or live sessions.

## First session

| | On your iPhone |
|:--:|:--|
| **01** | **Connect ChatGPT.** Approve sign-in on OpenAI’s page. The app saves your session in the iPhone Keychain. |
| **02** | **Set up phone control.** Keep Wi-Fi on and your phone upright. Allow Local Network access and the local VPN. If prompted, follow the pairing instructions below. |
| **03** | **Start session.** Confirm sharing and allow the microphone. Wait for **Listening**, then say *“Open Calculator and tap seven.”* |
| **04** | **Check the result.** Tap the Live Activity to return to Skydive. Choose **Pause** to take a break or **Stop session** to finish. |

<details>
<summary><strong>Pair this iPhone for the first time</strong></summary>

In **Settings → Phone control**, tap **Start pairing**. Wait for six digits to appear before leaving Skydive. Open the iPhone’s **Settings → Privacy & Security → Developer Mode**, select **Skydive**, and enter the code. Keep it private.

Return to Skydive and tap **Done** when the screen and touch checks finish. Future sessions reuse the saved pairing.

</details>

<details>
<summary><strong>Using Tailscale or another VPN?</strong></summary>

Skydive’s [embedded tunnel](Docs/embedded-tunnel.md) routes phone-control traffic back to the iPhone. Activating it can disconnect another VPN, including Tailscale. Stopping voice control leaves the tunnel available for the next session.

To turn it off, open **Settings → Phone control → … → Disconnect** in Skydive. Reconnect your usual VPN if needed.

</details>

## Build for iPhone

Use a **physical iPhone running iOS 27** with Developer Mode enabled. On the Mac, select Xcode 27, prepare the phone in Xcode, and use an Apple development team that supports the Network Extensions capability.

Install Git, Python 3, XcodeGen, ripgrep and Rust via rustup. Ensure both `cargo` and `rustup` are on your path.

```sh
git clone https://github.com/JuanQuenga/skydive-ios.git
cd skydive-ios
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Set your unique bundle ID and team ID in the ignored local configuration.

```xcconfig
PROBE_BUNDLE_ID = com.example.skydive
PROBE_TEAM = YOUR_TEAM_ID
```

```sh
bash Scripts/build-macos.sh
open CellUseDemo.xcodeproj
```

The [build script](Scripts/build-macos.sh) fetches the pinned dependencies, builds the Rust bridge, generates the Xcode project, compiles an unsigned device build, and runs the Swift package tests. Select the **CellUseDemo** scheme and your iPhone in Xcode. Choose **Product → Run** to sign and install **Skydive**.

## Privacy and control

> [!IMPORTANT]
> **Start session** shares your microphone and entire screen, including visible notifications. After the first confirmation, sharing starts with one tap. Returning to the app keeps sharing active until you pause or stop.

- **Your controls** · Use **Settings → Ask before sharing next time** to restore the confirmation. Sign out in Settings to remove the saved ChatGPT session.
- **Your data** · The local report records timings, command categories and outcomes. It excludes screenshots, audio, transcripts, typed text and coordinates. A new session replaces the report.
- **Your usage** · **Settings → Usage & last run** shows available account limits and estimates the change during a session. Rounding, delayed updates and other activity can affect the estimate.
- **Your safety** · A delivered tap can still hit the wrong target. Supervise actions, silence sensitive notifications and pause before opening private screens. Avoid purchases, passwords and destructive actions.

### Screen capture and microphone

Skydive streams a sequence of screenshots over WebRTC. It skips duplicate frames, waits for fresh images after taps and checks whether a list is still moving after a scroll. Fast animations can still make the next action take longer.

Use **Settings → Test microphone** to check sound locally without starting a session. **Test phone control** checks screenshot capture over the local VPN. Neither test sends audio or screenshots to OpenAI.

<details>
<summary><strong>Why we left out HEVC capture and Automation Mode</strong></summary>

- **HEVC display streaming.** During testing, both Skydive and Voice Memos received silence, even after Skydive closed. Restarting the iPhone restored sound. An [Apple engineer explains](https://developer.apple.com/forums/thread/837948) that interactive Device Hub sessions disable microphone and camera input for privacy. That makes the display service a likely cause. We couldn't confirm why the silence persisted or isolate the codec itself.
- **Automation Mode.** We tried reading the accessibility state of switches before tapping them. iOS sometimes requested a passcode on every session, startup could stall, and the automation indicator sometimes remained after Stop. This build uses screenshots to locate controls. Check important results, especially alarms.

</details>

## Inside the app

| Layer | What it does |
|---|---|
| [SwiftUI](Examples/CellUseDemo/GlideHome.swift) · [Metal](Examples/CellUseDemo/SkydiveGlass.swift) | Renders the glass mark and manages session controls. The animation respects Reduce Motion. |
| [WebRTC](Examples/CellUseDemo/GlideLive.swift) | Carries microphone audio, screen frames, commands and acknowledgments directly between the phone and Skydive. |
| [Frame processing](Examples/CellUseDemo/SkydiveRenderer.swift) | Resizes screen images off the main thread and skips identical frames when the screen is idle. |
| [Touch delivery](Examples/CellUseDemo/GlideCommands.swift) | Maintains contact through a drag and rejects queued input from an earlier screen after navigation. |
| [Live Activity](Examples/SkydiveActivity/SkydiveWidget.swift) | Shows session status on the Lock Screen and Dynamic Island. |
| [Local diagnostics](Examples/CellUseDemo/GlideDiagnostics.swift) | Records the last run and separates screen processing time from command execution. |

<details>
<summary><strong>Run the app checks on macOS</strong></summary>

```sh
set -e
for check in audio live reconnect login diagnostics renderer glass; do
  bash "Scripts/test-${check}.sh"
done
```

The glass test needs a Metal-capable Mac. These checks cover local behavior. Voice recognition, account access and accurate placement on the Home Screen still require a physical-device test.

</details>

## Credits

Built on [cell-use](https://github.com/Raynan00/cell-use/tree/61871a1df2ffe9850c13b599318b6c4e4292daee), [DeviceHub](https://github.com/JaviSoto/device-hub-ios), [idevice](https://github.com/jkcoxson/idevice) and [WebRTC](https://github.com/stasel/WebRTC). The live connection follows [Freefall’s protocol notes](https://github.com/colonelpanic8/freefall/blob/main/docs/protocol.md).

The Skydive artwork comes from the ChatGPT Mac app. This project is independent of OpenAI. See [LICENSE](LICENSE), [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md) for attribution.
