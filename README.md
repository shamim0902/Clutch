# Clutch

**Gesture-based file sharing between Macs.** Share any image or file from Preview, Finder or the system Share menu, make a fist at your camera, and the file drops onto a nearby Mac — but only once the person there mirrors a one-digit challenge with their fingers.

> Inspired by Huawei's "AI Gesture" feature on MateBook, built natively for macOS with Vision, MultipeerConnectivity, and a Share Extension. The Mac's camera indicator light is on hardware-wired power to the sensor, so it will come on whenever Clutch is actively detecting — same as FaceTime or Zoom.

Status: **working prototype.** It transfers files end-to-end between Macs on the same LAN. Classifier is a hand-pose heuristic, not a trained model — expect it to misread occasionally in poor light.

## How it works

```
   Preview / Finder / Photos                       (anywhere with a Share button)
            |
    Share ▸ Clutch                                 ← user clicks
            |
   Share Extension (sandboxed)
     - receives the file from the host app
     - copies it to its container cache
     - opens  gshare://share?path=<staged>
            |
   Main app (menu-bar background agent)
     - URL opens, arms the sharing mode
     - turns the camera on, watches for a fist
     - on fist: rolls a 2 / 3 / 4 code
                sends the file + the code to the first peer
     - releases camera when idle
            |
   Receiving Mac (also running Clutch)
     - the main app pops a small floating HUD
     - "show N fingers to accept" — Vision counts them
     - on match: moves the file into ~/Downloads
     - on 15 s silence: rejects, deletes the staged copy
```

**Why the challenge code?** An "open hand to accept" gate alone is weak — anyone at the receiver who opens their hand in the time window gets the file. The sender's screen shows a random digit (2, 3 or 4) the moment the fist fires. The person at the receiver has to look at that digit, walk over, and mirror exactly that many fingers held stably for ~0.5 s. 1-in-3 chance of accidental acceptance, held gesture rules out passing waves.

## Modules

```
Shared/
  ShareHandoff.swift          URL scheme + staged-filename contract

GestureShareExtension/        the Share Extension bundle (.appex)
  ShareViewController.swift   receives file from host, opens gshare:// URL
  GestureShareExtension.entitlements

GestureShare/                 the main macOS app
  GestureShareApp.swift       SwiftUI App, delegates to AppDelegate
  AppDelegate.swift           menu bar, HUD, arm state, URL handling
  DebugPreviewView.swift      floating window with camera preview + live stats
  ShareHUDView.swift          compact badge shown during active transfer
  CameraManager.swift         AVCaptureSession wrapper (front camera)
  HandGestureDetector.swift   VNDetectHumanHandPoseRequest
  GestureClassifier.swift     fingertip/MCP distance heuristic (0/1-4 fingers)
  GestureDebouncer.swift      stable-frames + cooldown (kills double fires)
  TransferProtocol.swift      challenge / accepted / rejected JSON messages
  PeerManager.swift           MultipeerConnectivity + buffered pending transfers
  Info.plist                  LSUIElement, URL scheme, camera + Bonjour perms

ClutchiOS/                    iPad companion app (receive-only in v1)
  ClutchApp.swift             SwiftUI App entry
  ContentView.swift           full-screen camera preview + challenge UI
  CameraPreviewUIView.swift   UIViewRepresentable wrapper for the preview layer
  Info.plist                  camera + local-network perms, Bonjour services
```

The iOS target compiles the shared core (`CameraManager`, `HandGestureDetector`, `GestureClassifier`, `GestureDebouncer`, `PeerManager`, `TransferProtocol`, `ShareHandoff`) unchanged. Platform-specific bits inside those files are guarded with `#if os(macOS)` / `#if os(iOS)`.

## Build

Requires Xcode 15+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/shamim0902/Clutch.git
cd Clutch
brew install xcodegen
xcodegen generate
xcodebuild -scheme GestureShare -configuration Debug \
           -derivedDataPath ./build build
open build/Build/Products/Debug/GestureShare.app
```

The first launch asks for Camera and Local Network permission. Then quit and re-launch so the Share Extension registers properly, and in any Share menu (Preview, Finder, Photos, Safari image right-click) click `Edit Extensions…` → toggle **GestureShare** on. From then on it's in every Share menu.

## Use

1. Launch Clutch — a hand icon appears in your menu bar. That's it; no dock icon, no window.
2. Open an image in Preview (or select a file in Finder). Click **Share ▸ GestureShare**.
3. The menu bar icon turns **orange** with "Make a fist". Camera LED comes on. **No window pops up.**
4. Hold a fist in front of your Mac's camera for a half-second.
5. Icon turns **blue**. Walk to the second Mac. Look at the challenge digit on the sender's menu bar (e.g. `Sharing: show 3 (12s)`).
6. On the receiving Mac, a small orange HUD appears — "Show 3 fingers to accept". Hold up three fingers. The HUD flips green `Saved to Downloads`, and the file is in `~/Downloads`.

**To cancel** while armed: click the menu bar icon → `Cancel sharing`. File is deleted, camera off.

## Debug window

Menu bar icon → **Show Camera Preview (debug)** (`⌘D`).

A floating window shows:
- Live camera feed with a frames-seen / hand-detected / pose overlay
- Current state (IDLE / ARMED / SENDING / RECEIVING) with color
- Active transfer details (file, peer, challenge digit, countdown, progress)
- Nearby Macs list with per-peer activity

Close the window → camera goes idle again.

## Menu bar

Click the hand icon for a status dropdown:

```
STATUS
   Armed - make a fist to send image.png
   Cancel sharing

CAMERA
   Frames seen: 1874
   Hand: Fist

NEARBY (1)
   Hasan's MacBook Pro  (connected)

RECENT
   Sent: logo.png · Hasan's iMac  2m ago
   Received: resume.pdf · Hasan's iMac  5m ago

Share a file from Preview or Finder's Share menu
Show Camera Preview (debug)                 ⌘D
Quit GestureShare                           ⌘Q
```

Refreshes every 0.5 s while open.

## iPad companion (receive-only)

Clutch on iPad runs as a regular app; when it's open, it discovers your Mac on the same Wi-Fi via the same `gshare-xfer` MC service and auto-advertises itself as a peer. Fisting a file on the Mac then sends it to the iPad; the iPad shows a full-screen camera preview + a big challenge digit, and the recipient holds up that many fingers at the iPad's camera to accept. Accepted files land in **Files → On My iPad → Clutch**.

### Install on an iPad

1. **iPadOS 16+**, in the same Wi-Fi network as the sending Mac.
2. **Developer Mode on the iPad:** Settings → Privacy & Security → Developer Mode → on → reboot.
3. Open `GestureShare.xcodeproj` in Xcode. Select the **ClutchiOS** scheme.
4. Select your iPad as the run destination (plug it in by cable, or add over Wi-Fi via Xcode → Window → Devices and Simulators).
5. In the ClutchiOS target's Signing & Capabilities, pick your personal Apple ID team. Free Apple IDs work — apps re-install every 7 days. Paid Apple Developer accounts make the install persist.
6. `Product → Run` (`⌘R`). First run may ask you to trust the developer profile on the iPad: Settings → General → VPN & Device Management → your Apple ID → Trust.
7. Grant **Camera** and **Local Network** permissions in the first-run prompts.

### Use

- Launch Clutch on iPad. Status reads "Looking for nearby Macs…" until the Mac is seen.
- On the Mac: share a file from Preview/Finder → GestureShare → fist at camera.
- iPad shows the challenge digit full-screen. Hold up that many fingers at the iPad's front camera. ~0.5 s of a stable count accepts it.
- File appears in **Files → On My iPad → Clutch**.

### iPad limits in v1

- **Receive-only** — the iPad can't initiate a share yet. Adding that needs an iOS Share Extension target (same pattern as the Mac).
- **Camera is on only during an incoming transfer.** When idle, Clutch shows a minimal "Ready" screen with no camera access; the LED only comes on while a receive is active.
- **No background receive.** Backgrounding the app disconnects the peer (standard iOS behavior for MC).
- **⚠️ Known camera issue on iPadOS 27 / iPad 10 (iPad13,18)** — in current testing, repeated receive cycles can trigger a memory leak in Apple's `avconferenced` camera-arbitration daemon, which iOS eventually kills. When that daemon dies it takes the camera subsystem with it, locking out all camera apps on the device until a reboot. The problem is a Jetsam kill of `avconferenced` at ~300 MB (confirmed via `JetsamEvent-*.ips`), not a crash in Clutch itself. Properly diagnosing this requires running Clutch attached to Xcode so iOS system logs can be captured during the failure. Until that's done, the iPad target is best treated as experimental; if you hit the lockout, delete the app and reboot. The Mac-to-Mac flow is unaffected.

## Testing without a second Mac

Launch a second instance against the same build. Both discover each other over Bonjour loopback:

```bash
open -n ./build/Build/Products/Debug/GestureShare.app
```

Both instances share the camera, so the end-to-end gesture flow is partially usable (fist fires on both; receiver accepts based on the digit visible to the person). Useful for exercising the peer discovery, challenge, and transfer code without a second machine.

## Security model

- **Camera light is unavoidable.** Mac's camera LED is wired directly to the sensor's power line. There is no software path to activate the sensor without the LED. Clutch keeps the camera off except while a share is active.
- **Transport is encrypted.** MultipeerConnectivity sessions use `MCEncryptionPreference.required`.
- **Receiver must demonstrate knowledge of the sender's challenge** before the file leaves temp staging. A naive "open-hand to accept" wouldn't do that.
- **No cloud.** Files move device-to-device over your LAN, never through a server.
- **Share Extension is sandboxed**, main app is not. The main app can reach into the extension's container to read the staged file and delete it after the transfer.

## Known limits (prototype)

- **Classifier is a distance heuristic**, not a trained model. Fist and finger counts work in reasonable light; thumb geometry is ignored. Thumbs-up reads as fist (four non-thumb fingers curled).
- **Challenge space is 3 values** (2, 3, 4). Enough to feel like intent, not cryptographic. Two-digit codes would be an easy upgrade.
- **Auto-pair.** Any Mac on the same LAN running Clutch is auto-accepted into the session. Fine for a demo at home; would need explicit pairing for public networks.
- **First peer wins.** Multipeer gives us no RSSI, so we can't rank by proximity. On a shared LAN with multiple peers you'd want UWB ranging (iOS-only API today).
- **File hand-off path** uses the staged copy in the extension's Caches dir. The main app cleans it up after a transfer completes or is cancelled, but a hard crash during a send could leave artifacts in `~/Library/Containers/dev.gshare.GestureShare.ShareExtension/Data/Library/Caches/GestureShare/pending/`.

## Next steps

- Trained hand-pose classifier (Vision + Create ML Action Classifier) for richer vocabulary (fist, open, peace, point, pinch)
- UWB proximity gate on supported Macs (`NearbyInteraction`, currently iOS-only — would need an iPhone bridge)
- Peer picker UI when multiple peers are visible
- Two-digit challenge mode for stronger auth
- Receiver-side acknowledgment flash on sender when delivered

## License

MIT. See [LICENSE](LICENSE).
