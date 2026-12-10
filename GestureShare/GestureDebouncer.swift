import Foundation

final class GestureDebouncer {
    private let stableFramesRequired: Int
    private let minimumInterval: TimeInterval
    private var lastReported: HandGesture = .unknown
    private var candidate: HandGesture = .unknown
    private var streak: Int = 0
    private var lastFiredAt: Date = .distantPast

    init(stableFrames: Int = 6, minimumInterval: TimeInterval = 1.5) {
        self.stableFramesRequired = stableFrames
        self.minimumInterval = minimumInterval
    }

    /// Returns a gesture only when it has been stable for N frames AND the
    /// cooldown since the last fire has passed. Returns .unknown otherwise.
    func update(with gesture: HandGesture) -> HandGesture {
        if gesture == candidate {
            streak += 1
        } else {
            candidate = gesture
            streak = 1
        }
        guard streak >= stableFramesRequired,
              candidate != .unknown,
              candidate != lastReported || Date().timeIntervalSince(lastFiredAt) > minimumInterval
        else { return .unknown }

        lastReported = candidate
        lastFiredAt = Date()
        return candidate
    }
}
