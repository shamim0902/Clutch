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
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer,
                                            orientation: .up)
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
