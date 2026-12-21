<div align="center">
  <img src="./docs/imgs/AppIcon.png" width="150" height="150"/>
  <h1>VoidDisplay</h1>
  <p>Make your Mac look right on any screen.</p>
  <a href="./README.zh-CN.md">简体中文</a>
</div>

VoidDisplay can make text sharper on external monitors. When you use your Mac remotely, you can create a virtual display for each screen at your desk and adjust its resolution and scaling independently.

## ✨ Features

### 🖥️ Virtual Displays

Give a headless Mac one or more independent HiDPI displays. Choose a target screen size, pixel dimensions and refresh rate. Start with a suggested workspace or edit the modes. You can create separate displays for two identical panels. Your remote desktop client determines how it maps those outputs.

For a supported external screen connected directly to the Mac, select the screen and try HiDPI enhancement. VoidDisplay creates a companion display for that connection and mirrors its output. Supersampling can improve text rendering without increasing the panel’s physical resolution. If the aspect ratio is known but macOS cannot determine the screen size, enter the diagonal for this connection.

Display order, running state, login restoration and primary selection are independent. Use **Set as Primary Display** to choose the primary. Risky mode changes have a 15-second trial. If you let it expire, VoidDisplay attempts to restore the previous settings. Before disabling or deleting the last independent output on a headless Mac, make sure you have another way to reach the machine.

### 👀 Preview

Check an independent virtual display in a floating window without switching macOS Spaces. Choose Fit or 1:1 and show or hide the cursor.

![Virtual display preview window](./docs/imgs/display-preview.png)

### 📡 LAN Screen Sharing

Share a built-in screen, external monitor or independent virtual display from the main window. The menu bar offers quick access to independent virtual displays. On a device on the same trusted LAN, open the complete link in a browser. Playback uses H.265 video over WebRTC with WebSocket signaling.

The browser page reports playback state and provides Fit, 1:1, fullscreen, expandable stream details and manual retry for recoverable connection failures. Host counts represent signaling connections, including separate tabs on one device. Confirm actual playback on the receiver.

## 💻 System Requirements

- macOS 15.6 or later
- Intel or Apple Silicon Mac

## 📥 Installation

### Download and first launch

1. Download the disk image for your Mac from [Releases](https://github.com/iamsyc/VoidDisplay/releases). Choose the file ending in `arm64.dmg` for Apple silicon or `intel64.dmg` for Intel.
2. Open the disk image, drag VoidDisplay to Applications, then launch it from there.

Release builds use ad hoc signing and have no Apple notarization. If macOS cannot verify the developer, consider **System Settings → Privacy & Security → Open Anyway** only after verifying the source and integrity of the download. If macOS reports that the app is damaged or may harm your Mac, stop and check the download. See [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445).

### Build from Source

1. Clone the repository and install the local tools from the repository root as described in [Build & Test](#build--test).
2. Open `VoidDisplay.xcworkspace` in Xcode 27.2.
3. Build and run (⌘R).

## 🚀 Getting Started

### Add a Virtual Display

1. Open VoidDisplay and click **+**.
2. Choose a preset or enter target pixels, diagonal and refresh rate. Check the suggested workspace and rendered pixels.
3. Choose **Create Only** or **Create & Enable**. Set **Auto-Restore on Login** independently.
4. After enabling the display, use **System Settings → Displays** to check the desktop arrangement. Move a window onto the display to check the output.

### Preview a Virtual Display

Select the display and click **Floating Preview**. If the display is off, VoidDisplay first tries to enable it. Close the floating window to stop previewing.

### Share a Screen over LAN

1. Use Settings to adjust the performance mode or port if needed.
2. Select your display and click **Web Sharing**. If the virtual display is off, VoidDisplay first tries to enable it. The sharing service starts on demand.
3. Copy the link or scan the QR code for that display.
4. Open the complete link on the receiving device on the same LAN and check that the picture updates.

The link and QR code contain a viewing credential. Closing the QR code keeps sharing active. Stopping sharing revokes the link. Use the new link when you restart sharing. After switching networks, click **Refresh LAN address**.

Anyone who has the full link and can reach the host can watch. The page and signaling use unencrypted HTTP and WebSocket traffic. Share only on a trusted LAN and avoid exposing the service through public port forwarding or tunnels. See [LAN Web View security](./docs/security/lan-web-view.md).

## ❓ Troubleshooting

**Why does preview or sharing need permission?**

> Creating displays and enabling enhancement do not require Screen Recording. For preview or sharing, grant VoidDisplay access under **System Settings → Privacy & Security** and retry for the selected display. Follow macOS instructions if a restart is required.

**The shared screen page won't open from another device?**

> Make sure your Mac and the viewing device are on the same local network (Wi-Fi or Ethernet). The URL shown in the app must be reachable from the other device.

**The browser opens but playback does not start?**

> Check whether the receiving device and browser support H.265 over WebRTC. SDR requires Main Level 6 and HDR requires Main 10 Level 6. If the page reports unsupported HDR, ask the host to share in SDR. For a connection interruption, use the page’s retry control.

**Virtual display failed to restore on app launch?**

> Check the display status and Diagnostics. Back up the following file before resetting configurations. An unreadable or unsupported file is left intact.
> `~/Library/Application Support/com.developerchen.voiddisplay/virtual-displays.json`

## 🛠️ Development

Run `swift run DisplayHostAcceptance --list-capabilities` to find [VoidDisplay’s internal display capabilities](./docs/testing/virtual-display-capabilities.md), their Swift entry points and their integration status. This command does not create a display.

### Build & Test

Build with Xcode 27.2 and Swift 6.4. The app targets macOS 15.6 or later. Your development Mac must run the required Xcode version.

```bash
# Install pinned local tooling with mise or Homebrew fallback
scripts/dev/bootstrap.sh
scripts/dev/doctor.sh

# During development, select the relevant Swift test or UI journey
scripts/ci/unit.sh --filter 'DisplayRuntimeQueueTests'
scripts/dev/validate.sh --ui-selector 'VoidDisplayUITests/HomeSmokeTests/testHomeCoreJourney'

# For standalone permission diagnostics only (candidate acceptance already builds its copy)
scripts/dev/build_signed_runtime.sh

# Before release, inspect the plan and run candidate acceptance once
scripts/dev/accept_candidate.sh --plan-only
scripts/dev/accept_candidate.sh --destination "platform=macOS,arch=$(uname -m)"
```

The candidate command starts the exact `app_path` recorded in `.ai-tmp/signed-runtime/current/signed-runtime-summary.json`. It uses an Xcode Personal Team development identity, a separate `.acceptance` bundle, isolated data and a test port. Keep the daily app running. Prepare Accessibility, screen recording for the test copy and Safari automation before the run. If Safari does not advertise H.265 Main Level 6, playback requires a locally installed Google Chrome. The report identifies the actual receiver. The command never installs the app or uploads local acceptance data. See the [testing strategy](docs/testing/testing-strategy.md).

The [documentation index](./docs/README.md) links the current architecture, testing strategy, CI and release workflows, and LAN security contract.

## 📄 License

[Apache License 2.0](./LICENSE)

## 🤝 Project Lineage

VoidDisplay is a long-term maintained continuation of the original project by Phineas Guo:
[guoPhineas/FreelyDisplay](https://github.com/guoPhineas/FreelyDisplay).

The current repository is maintained at
[iamsyc/VoidDisplay](https://github.com/iamsyc/VoidDisplay), with upstream contribution history preserved in Git.

## 🙏 Acknowledgements

This project uses the private `CGVirtualDisplay` framework. See [LICENSE_CGVirtualDisplay](./LICENSE_CGVirtualDisplay) for details.
