import SwiftUI
import AVFoundation

/// Observable mirror of the per-frame camera + app-mode state.
final class LiveState: ObservableObject {
    enum Mode: Equatable {
        case idle
        case armed(filename: String)
    }

    @Published var frameCount: Int = 0
    @Published var handPresent: Bool = false
    @Published var gesture: HandGesture = .unknown
    @Published var cameraRunning: Bool = false
    @Published var mode: Mode = .idle
    /// Non-nil when a fist was recognised but the send could not fire (e.g.
    /// no peer, no file). Shown in the debug UI so the user can see why.
    @Published var blockedReason: String?
}

struct DebugPreviewView: View {
    let session: AVCaptureSession
    @ObservedObject var state: LiveState
    @ObservedObject var peers: PeerManager
    @State private var now: Date = Date()
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CameraPreviewNSView(session: session)
                .frame(width: 400, height: 240)
                .background(Color.black)
                .cornerRadius(8)
                .overlay(alignment: .topLeading) {
                    cameraOverlay.padding(8)
                }

            Divider()
            statusPanel
            Divider()
            peerPanel

            Text("Close the window to stop the camera.")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(12)
        .onReceive(tick) { now = $0 }
    }

    // MARK: - Camera overlay

    private var cameraOverlay: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Frames", "\(state.frameCount)")
            row("Hand",   state.handPresent ? "YES" : "no")
            row("Pose",   state.gesture.displayName)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(6)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(.white)
    }

    // MARK: - Sharing status panel

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("STATE").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Circle().fill(stateColor).frame(width: 8, height: 8)
                Text(stateLabel).font(.caption.weight(.semibold))
            }
            statusDetails
        }
    }

    private var stateColor: Color {
        if peers.incoming != nil { return .green }
        if peers.outgoing != nil { return .blue }
        if case .armed = state.mode { return .orange }
        return .gray
    }

    private var stateLabel: String {
        if peers.incoming != nil { return "RECEIVING" }
        if peers.outgoing != nil { return "SENDING" }
        if case .armed = state.mode { return "ARMED" }
        return "IDLE"
    }

    @ViewBuilder
    private var statusDetails: some View {
        if let incoming = peers.incoming {
            let remaining = max(0, Int(incoming.expiresAt.timeIntervalSince(now).rounded()))
            kv("File",     incoming.filename)
            kv("From",     incoming.fromPeer)
            kv("Code",     "show \(incoming.challenge) finger\(incoming.challenge == 1 ? "" : "s")")
            kv("Time left","\(remaining)s")
        } else if let outgoing = peers.outgoing {
            let remaining = max(0, Int(outgoing.expiresAt.timeIntervalSince(now).rounded()))
            kv("File",     outgoing.filename)
            kv("Peer",     peers.connectedPeers.first?.displayName ?? "-")
            kv("Code",     "show \(outgoing.challenge) finger\(outgoing.challenge == 1 ? "" : "s") at other Mac")
            kv("Time left","\(remaining)s")
            if peers.transferProgress > 0 {
                ProgressView(value: peers.transferProgress)
                    .padding(.top, 2)
            }
        } else if case .armed(let filename) = state.mode {
            kv("File",   filename)
            kv("Action", "Waiting for your fist...")
            if let reason = state.blockedReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .padding(.top, 2)
            }
        } else {
            Text("Nothing in progress. Share a file from Preview to begin.")
                .font(.caption).foregroundStyle(.secondary)
        }

        if let accepted = peers.lastAcceptedBy, peers.outgoing == nil, peers.incoming == nil {
            Label("Last delivered to \(accepted)", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
                .padding(.top, 2)
        }
        if let saved = peers.lastReceived, peers.incoming == nil {
            Label("Saved: \(saved.lastPathComponent)", systemImage: "arrow.down.circle.fill")
                .font(.caption).foregroundStyle(.green)
                .padding(.top, 2)
        }
    }

    // MARK: - Peers panel

    private var peerPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("PEERS (\(uniquePeers.count))")
                .font(.caption2).foregroundStyle(.secondary)
            if uniquePeers.isEmpty {
                Text("Looking for nearby Macs...").font(.caption).foregroundStyle(.secondary)
                Text("For a local test, run a second instance: open -n …/GestureShare.app")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                ForEach(uniquePeers, id: \.self) { name in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connectedNames.contains(name) ? Color.green : Color.gray)
                            .frame(width: 7, height: 7)
                        Text(name).font(.caption)
                        Spacer()
                        Text(peerActivity(for: name))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var uniquePeers: [String] {
        let all = Set(peers.connectedPeers.map(\.displayName))
            .union(peers.discoveredPeers.map(\.displayName))
        return all.sorted()
    }

    private var connectedNames: Set<String> {
        Set(peers.connectedPeers.map(\.displayName))
    }

    private func peerActivity(for name: String) -> String {
        if let outgoing = peers.outgoing,
           peers.connectedPeers.first?.displayName == name {
            return "receiving \(outgoing.filename)"
        }
        if let incoming = peers.incoming, incoming.fromPeer == name {
            return "sending \(incoming.filename)"
        }
        if peers.lastAcceptedBy == name && peers.outgoing == nil {
            return "last delivery"
        }
        return connectedNames.contains(name) ? "connected" : "seen"
    }

    // MARK: - Small layout helpers

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k + ":").foregroundStyle(.white.opacity(0.65))
            Text(v)
        }
    }

    private func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(k)
                .font(.caption2).foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(v).font(.caption)
            Spacer()
        }
    }
}

// MARK: - AVCapture preview bridge

private final class PreviewNSViewImpl: NSView {
    let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer = previewLayer
        previewLayer.videoGravity = .resizeAspectFill
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}

struct CameraPreviewNSView: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView { PreviewNSViewImpl(session: session) }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
