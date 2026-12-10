import Vision
import Foundation

/// Coarse hand state. `extended(n)` reports how many non-thumb fingers are up
/// (1...4). Thumb is intentionally excluded — its geometry is unreliable with
/// the simple distance heuristic below.
enum HandGesture: Equatable {
    case fist
    case extended(Int)
    case unknown

    /// True for a clearly-open hand (3 or 4 non-thumb fingers up).
    var isOpenHand: Bool {
        if case .extended(let n) = self, n >= 3 { return true }
        return false
    }

    var displayName: String {
        switch self {
        case .fist: return "Fist"
        case .extended(let n): return "\(n) finger\(n == 1 ? "" : "s")"
        case .unknown: return "No hand"
        }
    }
}

enum GestureClassifier {
    static func classify(_ observation: VNHumanHandPoseObservation) -> HandGesture {
        // Low confidence threshold: Vision's hand pose confidences are often
        // 0.1 - 0.5 even for clearly-visible hands, especially under indoor
        // lighting or at distance.
        let minConf: Float = 0.1

        guard let points = try? observation.recognizedPoints(.all),
              let wrist = points[.wrist], wrist.confidence > minConf else {
            return .unknown
        }

        let tips: [VNHumanHandPoseObservation.JointName] =
            [.indexTip, .middleTip, .ringTip, .littleTip]
        let mcps: [VNHumanHandPoseObservation.JointName] =
            [.indexMCP, .middleMCP, .ringMCP, .littleMCP]

        var extendedCount = 0
        var curledCount = 0
        var confidentFingers = 0

        for (tipName, mcpName) in zip(tips, mcps) {
            guard let tip = points[tipName],
                  let mcp = points[mcpName],
                  tip.confidence > minConf, mcp.confidence > minConf else { continue }
            confidentFingers += 1
            let tipDist = distance(tip.location, wrist.location)
            let mcpDist = distance(mcp.location, wrist.location)
            if tipDist > mcpDist * 1.35 {
                extendedCount += 1
            } else if tipDist < mcpDist * 1.2 {
                curledCount += 1
            }
        }

        // Accept with as few as 2 confident fingers to stay usable in poor light.
        guard confidentFingers >= 2 else { return .unknown }

        if curledCount >= 2 && extendedCount == 0 { return .fist }
        if extendedCount >= 1 { return .extended(extendedCount) }
        return .unknown
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
