import SwiftUI

/// Compact floating badge that appears only while a transfer is active.
/// The 10-second silent arming phase (after a share click) shows nothing
/// here - just the menu-bar icon and countdown.
struct ShareHUDView: View {
    @ObservedObject var peers: PeerManager
    @State private var now: Date = Date()
    private let tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let incoming = peers.incoming {
                incomingView(incoming)
            } else if let outgoing = peers.outgoing {
                outgoingView(outgoing)
            } else if peers.lastReceived != nil {
                savedView(peers.lastReceived!)
            } else {
                EmptyView()
            }
        }
        .frame(width: 280)
        .padding(16)
        .onReceive(tick) { now = $0 }
    }

    private func incomingView(_ inc: IncomingTransfer) -> some View {
        let remaining = max(0, Int(inc.expiresAt.timeIntervalSince(now).rounded()))
        return VStack(spacing: 6) {
            Text("Incoming from \(inc.fromPeer)").font(.callout)
            Text(inc.filename)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Text("\(inc.challenge)")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .foregroundStyle(.orange)
            Text("Show \(inc.challenge) fingers to accept")
                .font(.caption)
            Text("\(remaining)s").font(.caption2).foregroundStyle(.secondary)
            Button("Decline") { peers.rejectIncoming() }
                .buttonStyle(.bordered)
        }
    }

    private func outgoingView(_ out: OutgoingTransfer) -> some View {
        let remaining = max(0, Int(out.expiresAt.timeIntervalSince(now).rounded()))
        return VStack(spacing: 6) {
            Text("Sending").font(.callout)
            Text(out.filename)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Text("\(out.challenge)")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .foregroundStyle(.blue)
            Text("Show \(out.challenge) fingers at the other Mac")
                .font(.caption)
                .multilineTextAlignment(.center)
            Text("\(remaining)s").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func savedView(_ url: URL) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.green)
            Text("Saved to Downloads").font(.callout)
            Text(url.lastPathComponent)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
}
