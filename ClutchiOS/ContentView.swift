import SwiftUI
import AVFoundation
import Combine

struct ContentView: View {
    @StateObject private var peers = PeerManager()
    @StateObject private var camera = CameraManager()
    @StateObject private var previewStore = SampleBufferPreviewStore()

    @State private var liveGesture: HandGesture = .unknown
    @State private var handInFrame: Bool = false
    @State private var cameraRunning: Bool = false
    @State private var cameraAuth: AVAuthorizationStatus = .notDetermined
    @State private var frameCount: Int = 0
    @State private var now: Date = Date()

    private let detector = HandGestureDetector()
    private let debouncer = GestureDebouncer()
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let incoming = peers.incoming {
                receivePanel(incoming)
            } else if let saved = peers.lastReceived {
                savedPanel(saved)
            } else {
                idlePanel
            }
        }
        .onAppear(perform: boot)
        .onDisappear(perform: shutdown)
        .onReceive(tick) { now = $0 }
        .onReceive(peers.$incoming) { handleIncomingChange($0) }
        .onReceive(peers.$lastReceived.dropFirst()) { url in
            guard url != nil else { return }
            // Auto-return to idle 5s after a successful save.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                peers.lastReceived = nil
            }
        }
    }

    // MARK: - Idle (minimal, no camera)

    private var idlePanel: some View {
        VStack(spacing: 18) {
            Image(systemName: "hand.raised.circle")
                .font(.system(size: 96))
                .foregroundStyle(.secondary)
            Text("Clutch").font(.system(size: 48, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text("Ready")
                .font(.title2).foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Circle()
                    .fill(peers.connectedPeers.isEmpty ? Color.gray : Color.green)
                    .frame(width: 10, height: 10)
                Text(nearbyLabel)
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, 10)
        }
        .padding(40)
    }

    private var nearbyLabel: String {
        let n = peers.connectedPeers.count
        if n == 0 { return "Looking for nearby Macs..." }
        return "\(n) Mac\(n == 1 ? "" : "s") nearby"
    }

    // MARK: - Receive (camera on, big challenge)

    private func receivePanel(_ inc: IncomingTransfer) -> some View {
        let remaining = max(0, Int(inc.expiresAt.timeIntervalSince(now).rounded()))
        return ZStack(alignment: .topTrailing) {
            VStack(spacing: 20) {
                VStack(spacing: 4) {
                    Text("Incoming from").font(.title3).foregroundStyle(.secondary)
                    Text(inc.fromPeer).font(.title.bold()).foregroundStyle(.white)
                    Text(inc.filename)
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal)
                }

                Text("\(inc.challenge)")
                    .font(.system(size: 220, weight: .bold, design: .rounded))
                    .foregroundStyle(.orange)

                Text("Show \(inc.challenge) finger\(inc.challenge == 1 ? "" : "s")")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.white)

                Text("\(remaining)s").font(.title3).foregroundStyle(.secondary)

                Button("Decline") { peers.rejectIncoming() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                diagnostics
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Live camera preview drawn from the sample buffers, so you can
            // see yourself and confirm your hand is actually in the frame.
            VStack(spacing: 4) {
                CameraPreviewUIView(store: previewStore)
                    .frame(width: 320, height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(handInFrame ? Color.green : Color.white.opacity(0.4),
                                    lineWidth: handInFrame ? 3 : 1)
                    )
                    .overlay(
                        Text(handInFrame ? "Hand detected: \(liveGesture.displayName)" : "Hold your hand in view")
                            .font(.caption.weight(.semibold))
                            .padding(6)
                            .background(.black.opacity(0.6), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(8),
                        alignment: .bottom
                    )
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private var diagnostics: some View {
        if cameraAuth == .denied || cameraAuth == .restricted {
            VStack(spacing: 4) {
                Label("Camera access denied", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                Text("Settings > ClutchiOS > Camera > On, then restart Clutch")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        } else if cameraAuth == .notDetermined {
            Text("Requesting camera permission...")
                .font(.caption).foregroundStyle(.secondary)
        } else if cameraRunning && frameCount == 0 {
            VStack(spacing: 2) {
                Text("Camera starting...").font(.caption).foregroundStyle(.secondary)
                Text("session: \(camera.statusText)")
                    .font(.caption2).foregroundStyle(.tertiary)
                if camera.statusText.contains("interrupted") {
                    Text("Clutch must be the FULL-SCREEN app (not floating) for camera.")
                        .font(.caption).foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }
            }
        } else if cameraRunning {
            Text("session: \(camera.statusText) · frames \(frameCount) · hand \(handInFrame ? "yes" : "no") · \(liveGesture.displayName)")
                .font(.caption2).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Saved confirmation (auto-dismiss)

    private func savedPanel(_ url: URL) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 140))
                .foregroundStyle(.green)
            Text("Saved to Files")
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(url.lastPathComponent)
                .font(.title3).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal)
            Text("Files > On My iPad > Clutch")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(30)
    }

    // MARK: - Lifecycle

    private func boot() {
        peers.start()
        cameraAuth = AVCaptureDevice.authorizationStatus(for: .video)
        camera.onSampleBuffer = { [previewStore] buf in
            let det = detector.classify(sampleBuffer: buf)
            previewStore.submit(buf)
            DispatchQueue.main.async {
                frameCount &+= 1
                handInFrame = det.handPresent
                liveGesture = det.gesture
                let stable = debouncer.update(with: det.gesture)
                guard stable != .unknown else { return }
                if let incoming = peers.incoming,
                   case .extended(let n) = stable,
                   n == incoming.challenge {
                    peers.acceptIncoming()
                }
            }
        }
    }

    private func shutdown() {
        camera.stop()
        peers.stop()
    }

    private func handleIncomingChange(_ incoming: IncomingTransfer?) {
        if incoming != nil {
            // Pre-check and proactively request permission so the UI can
            // show a useful message if the user previously denied access.
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            cameraAuth = status
            if status == .notDetermined {
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    DispatchQueue.main.async {
                        cameraAuth = granted ? .authorized : .denied
                        if granted { camera.start() }
                    }
                }
            } else if status == .authorized {
                camera.start()
            }
            // If denied/restricted, do not try to start - the UI will prompt
            // the user to flip the toggle in Settings instead.
            cameraRunning = (status == .authorized)
            frameCount = 0
        } else {
            camera.stop()
            previewStore.clear()
            cameraRunning = false
            handInFrame = false
            liveGesture = .unknown
            frameCount = 0
        }
    }
}
