import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Sharing mode after a share click. Persists until the user gestures a fist
/// (file goes out, state returns to .idle) or picks Cancel sharing in the menu.
enum ArmState: Equatable {
    case idle
    case armed(fileURL: URL)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var hudWindow: NSWindow?
    private var uiTick: Timer?
    private var openMenuTick: Timer?
    private var cancellables = Set<AnyCancellable>()

    let peers = PeerManager()
    let camera = CameraManager()
    private let detector = HandGestureDetector()
    private let debouncer = GestureDebouncer()

    /// What the camera is seeing right now - every frame, not debounced. Used
    /// for the live display in the menu + debug window; actions still use the
    /// debounced value.
    let liveState = LiveState()
    private var lastHandSeenAt: Date?
    private var debugWindow: NSWindow?
    private var debugModeOn: Bool = false

    private var armState: ArmState = .idle {
        didSet { updateStatusBar() }
    }

    private let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    // MARK: - App lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        peers.start()
        wireCamera()
        setupStatusItem()
        observePeerState()
        startUITick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        camera.stop()
        peers.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let path = ShareHandoff.path(from: url) else { continue }
            armForShare(fileURL: URL(fileURLWithPath: path))
            break
        }
    }

    // MARK: - Arming (stays on until the user gestures or cancels)

    private func armForShare(fileURL: URL) {
        armState = .armed(fileURL: fileURL)
        liveState.mode = .armed(filename: ShareHandoff.displayName(fileURL.lastPathComponent))
        liveState.blockedReason = nil
        startCamera()
    }

    @objc private func cancelArm() {
        if case .armed(let url) = armState {
            let filename = ShareHandoff.displayName(url.lastPathComponent)
            try? FileManager.default.removeItem(at: url)
            peers.log(.init(kind: .cancelled, peer: nil, filename: filename))
        }
        armState = .idle
        liveState.mode = .idle
        liveState.blockedReason = nil
        stopCameraIfIdle()
    }

    private func startCamera() {
        camera.start()
        liveState.cameraRunning = true
    }

    private func stopCameraIfIdle() {
        // Debug preview window keeps the camera on so the user can test poses.
        if debugModeOn { return }
        if case .idle = armState,
           peers.outgoing == nil,
           peers.incoming == nil {
            camera.stop()
            liveState.cameraRunning = false
            liveState.gesture = .unknown
            liveState.handPresent = false
            liveState.frameCount = 0
            lastHandSeenAt = nil
        }
    }

    // MARK: - Camera + gestures

    private func wireCamera() {
        camera.onSampleBuffer = { [weak self] buf in
            guard let self = self else { return }
            let det = self.detector.classify(sampleBuffer: buf)
            DispatchQueue.main.async {
                self.liveState.frameCount &+= 1
                self.liveState.handPresent = det.handPresent
                self.liveState.gesture = det.gesture
                if det.handPresent { self.lastHandSeenAt = Date() }
                let stable = self.debouncer.update(with: det.gesture)
                if stable != .unknown { self.handleGesture(stable) }
            }
        }
    }

    private func handleGesture(_ gesture: HandGesture) {
        if let incoming = peers.incoming {
            if case .extended(let n) = gesture, n == incoming.challenge {
                peers.acceptIncoming()
            }
            return
        }

        guard case .armed(let fileURL) = armState else { return }
        guard case .fist = gesture else { return }

        // Fist recognised - diagnose why we can't actually send, if we can't.
        if peers.outgoing != nil {
            liveState.blockedReason = "A transfer is already in flight"
            return
        }
        if peers.connectedPeers.isEmpty {
            liveState.blockedReason = "Fist detected, but no nearby Mac is connected"
            return
        }

        guard peers.sendFile(fileURL) != nil else {
            liveState.blockedReason = "Send did not start (file unreadable?)"
            return
        }

        armState = .idle
        liveState.mode = .idle
        liveState.blockedReason = nil
    }

    // MARK: - Peer state observation

    private func observePeerState() {
        peers.$incoming
            .receive(on: DispatchQueue.main)
            .sink { [weak self] incoming in
                guard let self = self else { return }
                if incoming != nil {
                    self.startCamera()
                    self.presentHUD()
                } else {
                    if self.peers.outgoing == nil { self.closeHUD() }
                    self.stopCameraIfIdle()
                }
                self.updateStatusBar()
            }
            .store(in: &cancellables)

        peers.$outgoing
            .receive(on: DispatchQueue.main)
            .sink { [weak self] outgoing in
                guard let self = self else { return }
                if outgoing != nil {
                    self.presentHUD()
                } else {
                    if self.peers.incoming == nil { self.closeHUD() }
                    self.stopCameraIfIdle()
                }
                self.updateStatusBar()
            }
            .store(in: &cancellables)
    }

    // MARK: - Status bar text

    private func startUITick() {
        uiTick = Timer.scheduledTimer(withTimeInterval: 0.5,
                                      repeats: true) { [weak self] _ in
            self?.updateStatusBar()
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        rebuildMenu()
        updateStatusBar()
    }

    private func updateStatusBar() {
        guard let button = statusItem?.button else { return }

        if case .armed = armState {
            button.image = NSImage(systemSymbolName: "hand.raised.circle.fill",
                                   accessibilityDescription: "GestureShare armed")
            button.contentTintColor = .systemOrange
            button.title = " Make a fist"
        } else if let outgoing = peers.outgoing {
            let remaining = max(0, Int(outgoing.expiresAt.timeIntervalSinceNow.rounded()))
            button.image = NSImage(systemSymbolName: "paperplane.circle.fill",
                                   accessibilityDescription: "GestureShare sending")
            button.contentTintColor = .systemBlue
            button.title = " Sharing: show \(outgoing.challenge) (\(remaining)s)"
        } else if let incoming = peers.incoming {
            let remaining = max(0, Int(incoming.expiresAt.timeIntervalSinceNow.rounded()))
            button.image = NSImage(systemSymbolName: "arrow.down.circle.fill",
                                   accessibilityDescription: "GestureShare receiving")
            button.contentTintColor = .systemGreen
            button.title = " Receiving: show \(incoming.challenge) (\(remaining)s)"
        } else {
            button.image = NSImage(systemSymbolName: "hand.raised.circle",
                                   accessibilityDescription: "GestureShare")
            button.contentTintColor = nil
            button.title = ""
        }
    }

    @objc private func quit() {
        camera.stop()
        peers.stop()
        NSApp.terminate(nil)
    }

    // MARK: - Menu content

    // Rebuild the menu whenever it is about to appear, and (while open) every
    // 0.5s so countdowns and the live gesture track reality.

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        openMenuTick?.invalidate()
        openMenuTick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.rebuildMenu()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        openMenuTick?.invalidate()
        openMenuTick = nil
    }

    private func rebuildMenu() {
        guard let menu = statusItem?.menu else { return }
        menu.removeAllItems()

        addStatusSection(to: menu)
        menu.addItem(.separator())
        addLiveGestureSection(to: menu)
        menu.addItem(.separator())
        addNearbySection(to: menu)
        menu.addItem(.separator())
        addRecentSection(to: menu)
        menu.addItem(.separator())

        let hint = disabledItem("Share a file from Preview or Finder's Share menu")
        menu.addItem(hint)
        menu.addItem(.separator())

        let debugTitle = debugModeOn ? "Hide Camera Preview" : "Show Camera Preview (debug)"
        let debugItem = NSMenuItem(title: debugTitle,
                                   action: #selector(toggleDebugPreview),
                                   keyEquivalent: "d")
        debugItem.target = self
        menu.addItem(debugItem)

        menu.addItem(NSMenuItem(title: "Quit GestureShare",
                                action: #selector(quit),
                                keyEquivalent: "q"))
    }

    @objc private func toggleDebugPreview() {
        if debugModeOn {
            closeDebugPreview()
        } else {
            openDebugPreview()
        }
    }

    private func openDebugPreview() {
        debugModeOn = true
        startCamera()
        if debugWindow == nil {
            let view = DebugPreviewView(session: camera.session,
                                        state: liveState,
                                        peers: peers)
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.setContentSize(NSSize(width: 424, height: 540))
            window.title = "GestureShare - Camera (debug)"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.center()
            window.delegate = self
            debugWindow = window
        }
        debugWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closeDebugPreview() {
        debugModeOn = false
        debugWindow?.close()
        debugWindow = nil
        stopCameraIfIdle()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === debugWindow else { return }
        debugModeOn = false
        debugWindow = nil
        stopCameraIfIdle()
    }

    private func addStatusSection(to menu: NSMenu) {
        menu.addItem(sectionHeader("Status"))
        let line: String
        if case .armed(let url) = armState {
            let name = ShareHandoff.displayName(url.lastPathComponent)
            line = "Armed - make a fist to send \(name)"
        } else if let outgoing = peers.outgoing {
            let remaining = max(0, Int(outgoing.expiresAt.timeIntervalSinceNow.rounded()))
            line = "Sending \(outgoing.filename) - show \(outgoing.challenge) at other Mac (\(remaining)s)"
        } else if let incoming = peers.incoming {
            let remaining = max(0, Int(incoming.expiresAt.timeIntervalSinceNow.rounded()))
            line = "Incoming \(incoming.filename) from \(incoming.fromPeer) - show \(incoming.challenge) fingers (\(remaining)s)"
        } else {
            line = "Ready"
        }
        menu.addItem(disabledItem("   \(line)"))

        if case .armed = armState {
            let cancel = NSMenuItem(title: "   Cancel sharing",
                                    action: #selector(cancelArm),
                                    keyEquivalent: "")
            cancel.target = self
            menu.addItem(cancel)
        }
    }

    private func addLiveGestureSection(to menu: NSMenu) {
        menu.addItem(sectionHeader("Camera"))
        if !liveState.cameraRunning {
            menu.addItem(disabledItem("   Off (starts on share click)"))
            return
        }
        menu.addItem(disabledItem("   Frames seen: \(liveState.frameCount)"))

        if !liveState.handPresent {
            if let last = lastHandSeenAt {
                let secondsAgo = Int(Date().timeIntervalSince(last))
                menu.addItem(disabledItem("   No hand in frame (last seen \(secondsAgo)s ago)"))
            } else {
                menu.addItem(disabledItem("   No hand detected yet - hold your hand up to the camera"))
            }
            return
        }
        switch liveState.gesture {
        case .fist:
            menu.addItem(disabledItem("   Hand: Fist"))
        case .extended(let n):
            menu.addItem(disabledItem("   Hand: \(n) finger\(n == 1 ? "" : "s") extended"))
        case .unknown:
            menu.addItem(disabledItem("   Hand detected, pose unclear"))
        }
        if case .fist = liveState.gesture, case .armed = armState {
            menu.addItem(disabledItem("   Firing send..."))
        }
    }

    private func addNearbySection(to menu: NSMenu) {
        let connected = peers.connectedPeers.map(\.displayName)
        let discovered = peers.discoveredPeers.map(\.displayName)
        let all = Array(Set(connected + discovered)).sorted()
        menu.addItem(sectionHeader("Nearby (\(all.count))"))

        if all.isEmpty {
            menu.addItem(disabledItem("   Looking for nearby Macs..."))
        } else {
            let connectedSet = Set(connected)
            for name in all {
                let tag = connectedSet.contains(name) ? "connected" : "seen"
                menu.addItem(disabledItem("   \(name)  (\(tag))"))
            }
        }
    }

    private func addRecentSection(to menu: NSMenu) {
        menu.addItem(sectionHeader("Recent"))
        let last = peers.events.suffix(6).reversed()
        if last.isEmpty {
            menu.addItem(disabledItem("   No activity yet"))
        } else {
            for event in last {
                menu.addItem(disabledItem("   \(formatEvent(event))"))
            }
        }
    }

    private func formatEvent(_ e: TransferEvent) -> String {
        let when = relativeFormatter.localizedString(for: e.at, relativeTo: Date())
        let arrow: String
        switch e.kind {
        case .sent:      arrow = "Sent"
        case .received:  arrow = "Received"
        case .failed:    arrow = "Failed"
        case .cancelled: arrow = "Cancelled"
        }
        let peer = e.peer.map { " · \($0)" } ?? ""
        return "\(arrow): \(e.filename)\(peer)  \(when)"
    }

    private func sectionHeader(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title.uppercased(), action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(
            string: title.uppercased(),
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        return item
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: - HUD (only during active transfer, sender or receiver)

    private func presentHUD() {
        if hudWindow == nil {
            let view = ShareHUDView(peers: peers)
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.setContentSize(NSSize(width: 300, height: 220))
            window.title = "GestureShare"
            window.styleMask = [.titled, .closable]
            window.level = .floating
            window.isReleasedWhenClosed = false
            window.center()
            hudWindow = window
        }
        hudWindow?.orderFrontRegardless()
    }

    private func closeHUD() {
        hudWindow?.close()
        hudWindow = nil
    }
}
