import Foundation
import MultipeerConnectivity
#if os(iOS)
import UIKit
#endif

/// A challenged, buffered inbound transfer waiting on the receiver's finger-count
/// gesture. Exposed to the UI; cleared when accepted, rejected, or timed out.
struct IncomingTransfer: Equatable {
    let challenge: Int
    let tempURL: URL
    let filename: String
    let fromPeer: String
    let expiresAt: Date
}

/// Mirror state on the sender: the file was handed to the transport with a
/// challenge code the user must relay verbally or by showing on-screen.
struct OutgoingTransfer: Equatable {
    let challenge: Int
    let filename: String
    let expiresAt: Date
}

/// A record shown in the menu-bar "Recent" section.
struct TransferEvent: Identifiable, Equatable {
    enum Kind: String {
        case sent         // sender saw the receiver's .accepted
        case received     // receiver moved the file into ~/Downloads
        case failed       // sender's TTL expired without an .accepted
        case cancelled    // sender armed but never gestured in the arm window
    }
    let id: UUID
    let kind: Kind
    let peer: String?
    let filename: String
    let at: Date

    init(kind: Kind, peer: String?, filename: String) {
        self.id = UUID()
        self.kind = kind
        self.peer = peer
        self.filename = filename
        self.at = Date()
    }
}

final class PeerManager: NSObject, ObservableObject {
    static let serviceType = "gshare-xfer"
    static let transferTTL: TimeInterval = 30

    @Published var connectedPeers: [MCPeerID] = []
    @Published var discoveredPeers: [MCPeerID] = []
    @Published var transferProgress: Double = 0
    @Published var incoming: IncomingTransfer?
    @Published var outgoing: OutgoingTransfer?
    @Published var lastAcceptedBy: String?
    @Published var lastReceived: URL?
    @Published var events: [TransferEvent] = []

    private let maxEventsRetained = 20

    private let peerID: MCPeerID
    private lazy var session: MCSession = {
        let s = MCSession(peer: peerID,
                          securityIdentity: nil,
                          encryptionPreference: .required)
        s.delegate = self
        return s
    }()
    private lazy var advertiser = MCNearbyServiceAdvertiser(
        peer: peerID, discoveryInfo: nil, serviceType: Self.serviceType)
    private lazy var browser = MCNearbyServiceBrowser(
        peer: peerID, serviceType: Self.serviceType)

    private var progressObservation: NSKeyValueObservation?

    // Receiver-side correlation: a challenge may arrive before the resource, or
    // vice versa. Hold both until we have each, then present an IncomingTransfer.
    private var pendingChallenge: (code: Int, filename: String, peer: String)?
    private var pendingTempURL: (url: URL, filename: String, peer: String)?
    private var expiryTimer: Timer?

    override init() {
        #if os(macOS)
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        let name = UIDevice.current.name
        #endif
        self.peerID = MCPeerID(displayName: name)
        super.init()
    }

    func start() {
        advertiser.delegate = self
        browser.delegate = self
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
    }

    func stop() {
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
    }

    /// Record an event in the recent-activity log. Safe to call from any thread.
    func log(_ event: TransferEvent) {
        DispatchQueue.main.async {
            self.events.append(event)
            if self.events.count > self.maxEventsRetained {
                self.events.removeFirst(self.events.count - self.maxEventsRetained)
            }
        }
    }

    // MARK: - Sender side

    /// Generates a challenge code, announces it to the first peer, then sends
    /// the file. Returns the code so the UI can show it to the user.
    @discardableResult
    func sendFile(_ url: URL) -> Int? {
        guard let peer = connectedPeers.first else { return nil }
        let code = Challenge.random()
        let filename = ShareHandoff.displayName(url.lastPathComponent)

        let msg = TransferMessage.challenge(code: code, filename: filename)
        if let data = msg.encoded() {
            try? session.send(data, toPeers: [peer], with: .reliable)
        }

        let progress = session.sendResource(
            at: url, withName: filename, toPeer: peer
        ) { [weak self] error in
            DispatchQueue.main.async { self?.transferProgress = 0 }
            if let error { print("Send error:", error) }
        }
        progressObservation = progress?.observe(\.fractionCompleted) { [weak self] p, _ in
            DispatchQueue.main.async { self?.transferProgress = p.fractionCompleted }
        }

        DispatchQueue.main.async {
            self.outgoing = OutgoingTransfer(
                challenge: code,
                filename: filename,
                expiresAt: Date().addingTimeInterval(Self.transferTTL))
        }
        // Clear the sender's challenge chip after the TTL even if the receiver
        // never confirms (e.g. they declined off-screen).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.transferTTL) { [weak self] in
            guard let self, let out = self.outgoing, out.filename == filename else { return }
            self.outgoing = nil
            self.log(.init(kind: .failed, peer: peer.displayName, filename: filename))
        }
        return code
    }

    // MARK: - Receiver side

    /// Called by the UI when the receiver's debounced gesture matches the
    /// pending challenge code. Moves the buffered file into ~/Downloads.
    func acceptIncoming() {
        guard let inc = incoming else { return }
        #if os(macOS)
        let destDir = FileManager.default.urls(for: .downloadsDirectory,
                                               in: .userDomainMask)[0]
        #else
        // iOS/iPadOS: save into the app's Documents dir so the file appears
        // under "On My iPad > Clutch" in the Files app.
        let destDir = FileManager.default.urls(for: .documentDirectory,
                                               in: .userDomainMask)[0]
        #endif
        let dest = uniqueDestination(for:
            destDir.appendingPathComponent(inc.filename))
        do {
            try FileManager.default.moveItem(at: inc.tempURL, to: dest)
        } catch {
            print("Move error:", error)
            return
        }
        notifySender(.accepted(filename: inc.filename), peerName: inc.fromPeer)
        clearPending()
        DispatchQueue.main.async { self.lastReceived = dest }
        log(.init(kind: .received, peer: inc.fromPeer, filename: inc.filename))
    }

    func rejectIncoming() {
        guard let inc = incoming else { return }
        try? FileManager.default.removeItem(at: inc.tempURL)
        notifySender(.rejected(filename: inc.filename), peerName: inc.fromPeer)
        clearPending()
    }

    private func notifySender(_ msg: TransferMessage, peerName: String) {
        guard let peer = session.connectedPeers.first(where: { $0.displayName == peerName }),
              let data = msg.encoded() else { return }
        try? session.send(data, toPeers: [peer], with: .reliable)
    }

    private func tryPresentIncoming() {
        guard let ch = pendingChallenge,
              let f = pendingTempURL,
              ch.filename == f.filename,
              ch.peer == f.peer else { return }
        let expiry = Date().addingTimeInterval(Self.transferTTL)
        let incoming = IncomingTransfer(
            challenge: ch.code,
            tempURL: f.url,
            filename: f.filename,
            fromPeer: f.peer,
            expiresAt: expiry)
        pendingChallenge = nil
        pendingTempURL = nil
        DispatchQueue.main.async {
            self.incoming = incoming
            self.scheduleExpiry(at: expiry)
        }
    }

    private func scheduleExpiry(at date: Date) {
        expiryTimer?.invalidate()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: max(0, date.timeIntervalSinceNow),
                                           repeats: false) { [weak self] _ in
            self?.rejectIncoming()
        }
    }

    private func clearPending() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        DispatchQueue.main.async { self.incoming = nil }
    }

    private func uniqueDestination(for url: URL) -> URL {
        var candidate = url
        var i = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            let newName = "\(base) (\(i))\(ext.isEmpty ? "" : "." + ext)"
            candidate = url.deletingLastPathComponent().appendingPathComponent(newName)
            i += 1
        }
        return candidate
    }
}

// MARK: - MCSessionDelegate

extension PeerManager: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { self.connectedPeers = session.connectedPeers }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let msg = TransferMessage.decode(data) else { return }
        switch msg.kind {
        case .challenge:
            guard let code = msg.code, let filename = msg.filename else { return }
            pendingChallenge = (code, filename, peerID.displayName)
            tryPresentIncoming()
        case .accepted:
            let filename = msg.filename ?? outgoing?.filename ?? "file"
            DispatchQueue.main.async {
                self.lastAcceptedBy = peerID.displayName
                self.outgoing = nil
            }
            log(.init(kind: .sent, peer: peerID.displayName, filename: filename))
        case .rejected:
            let filename = msg.filename ?? outgoing?.filename ?? "file"
            DispatchQueue.main.async { self.outgoing = nil }
            log(.init(kind: .failed, peer: peerID.displayName, filename: filename))
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream,
                 withName streamName: String, fromPeer peerID: MCPeerID) {}

    func session(_ session: MCSession,
                 didStartReceivingResourceWithName name: String,
                 fromPeer peerID: MCPeerID,
                 with progress: Progress) {
        progressObservation = progress.observe(\.fractionCompleted) { [weak self] p, _ in
            DispatchQueue.main.async { self?.transferProgress = p.fractionCompleted }
        }
    }

    func session(_ session: MCSession,
                 didFinishReceivingResourceWithName name: String,
                 fromPeer peerID: MCPeerID,
                 at localURL: URL?,
                 withError error: Error?) {
        DispatchQueue.main.async { self.transferProgress = 0 }
        guard let localURL, error == nil else { return }

        // Move into our own temp dir so MC's cleanup can't yank it out from under us.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GestureShare", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempFile = tempDir.appendingPathComponent(UUID().uuidString + "-" + name)
        do {
            try FileManager.default.moveItem(at: localURL, to: tempFile)
        } catch {
            print("Buffer error:", error)
            return
        }
        pendingTempURL = (tempFile, name, peerID.displayName)
        tryPresentIncoming()
    }
}

// MARK: - Advertiser + Browser

extension PeerManager: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                    didReceiveInvitationFromPeer peerID: MCPeerID,
                    withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        invitationHandler(true, session)
    }
}

extension PeerManager: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser,
                 foundPeer peerID: MCPeerID,
                 withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async {
            if !self.discoveredPeers.contains(peerID) {
                self.discoveredPeers.append(peerID)
            }
        }
        // Tie-breaker: when both peers browse+advertise, simultaneous
        // invitations can collide and neither session establishes. Only the
        // lexicographically-greater peer (case-insensitive, so 's' > 'i'
        // regardless of case) invites; the other waits.
        if self.peerID.displayName.lowercased() > peerID.displayName.lowercased() {
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 10)
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            self.discoveredPeers.removeAll { $0 == peerID }
        }
    }
}
