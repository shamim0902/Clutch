import SwiftUI
import AVFoundation
import Combine

struct ContentView: View {
    @StateObject private var peers = PeerManager()
    @StateObject private var camera = CameraManager()

    @State private var liveGesture: HandGesture = .unknown
    @State private var handInFrame: Bool = false
    @State private var frameCount: Int = 0
    @State private var now: Date = Date()

    private let detector = HandGestureDetector()
    private let debouncer = GestureDebouncer()
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack(alignment: .bottom) {
            CameraPreviewUIView(session: camera.session)
                .ignoresSafeArea()

            overlayCard
                .padding(20)
        }
        .onAppear(perform: boot)
        .onDisappear(perform: shutdown)
        .onReceive(tick) { now = $0 }
    }

    // MARK: - Overlay

    private var overlayCard: some View {
        VStack(spacing: 14) {
            if let incoming = peers.incoming {
                incomingPanel(incoming)
            } else if let received = peers.lastReceived {
                savedPanel(received)
            } else {
                idlePanel
            }
        }
        .padding(20)
        .frame(maxWidth: 420)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var idlePanel: some View {
        VStack(spacing: 8) {
            Text("Clutch").font(.largeTitle.bold())
            Text("Ready to receive from nearby Macs")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 6) {
                Circle()
                    .fill(peers.connectedPeers.isEmpty ? Color.gray : Color.green)
                    .frame(width: 8, height: 8)
                Text(peerLabel).font(.caption).foregroundStyle(.secondary)
            }

            Text("Camera: \(frameCount) frames · hand \(handInFrame ? "yes" : "no") · \(liveGesture.displayName)")
                .font(.caption2).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }

    private var peerLabel: String {
        if peers.connectedPeers.isEmpty { return "Looking for nearby Macs..." }
        return "Connected: " + peers.connectedPeers.map(\.displayName).joined(separator: ", ")
    }

    private func incomingPanel(_ inc: IncomingTransfer) -> some View {
        let remaining = max(0, Int(inc.expiresAt.timeIntervalSince(now).rounded()))
        return VStack(spacing: 8) {
            Text("Incoming from \(inc.fromPeer)").font(.headline)
            Text(inc.filename)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)

            Text("\(inc.challenge)")
                .font(.system(size: 120, weight: .bold, design: .rounded))
                .foregroundStyle(.orange)

            Text("Show \(inc.challenge) finger\(inc.challenge == 1 ? "" : "s") to accept")
                .font(.title3)
                .multilineTextAlignment(.center)

            Text("\(remaining)s").font(.caption).foregroundStyle(.secondary)

            Button("Decline") { peers.rejectIncoming() }
                .buttonStyle(.bordered)
        }
    }

    private func savedPanel(_ url: URL) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 60))
                .foregroundStyle(.green)
            Text("Saved to Files").font(.headline)
            Text(url.lastPathComponent)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Text("Find it in Files > On My iPad > Clutch")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - Lifecycle

    private func boot() {
        peers.start()
        camera.onSampleBuffer = { buf in
            let det = detector.classify(sampleBuffer: buf)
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
        camera.start()
    }

    private func shutdown() {
        camera.stop()
        peers.stop()
    }
}
