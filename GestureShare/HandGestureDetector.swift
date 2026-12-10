import Vision
import CoreMedia

/// What the detector saw this frame. `handObservations` is the raw count from
/// Vision (0 means Vision found nothing, >0 means Vision found a hand but the
/// classifier may still not have fit a gesture). Useful for diagnostics.
struct HandDetection {
    let handObservations: Int
    let gesture: HandGesture

    var handPresent: Bool { handObservations > 0 }
}

final class HandGestureDetector {
    private let request: VNDetectHumanHandPoseRequest

    init() {
        request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
    }

    func classify(sampleBuffer: CMSampleBuffer) -> HandDetection {
        // iPad / iPhone front camera delivers portrait-native frames where
        // "up" in the real world is to the right in the raw buffer, so Vision
        // needs .right to interpret the hand correctly. macOS FaceTime cameras
        // deliver landscape frames that are already upright for Vision.
        #if os(iOS)
        let orientation: CGImagePropertyOrientation = .right
        #else
        let orientation: CGImagePropertyOrientation = .up
        #endif
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer,
                                            orientation: orientation)
        do {
            try handler.perform([request])
        } catch {
            return HandDetection(handObservations: 0, gesture: .unknown)
        }
        let observations = request.results ?? []
        guard let first = observations.first else {
            return HandDetection(handObservations: 0, gesture: .unknown)
        }
        return HandDetection(handObservations: observations.count,
                             gesture: GestureClassifier.classify(first))
    }
}
