import SwiftUI
import AVFoundation
import UIKit
import CoreImage

/// Fallback preview that draws frames from a sample-buffer stream directly,
/// bypassing AVCaptureVideoPreviewLayer. The system layer wouldn't render in
/// a non-foreground / windowed Clutch on iPadOS 27, even with multitasking
/// camera access enabled - but sample buffers deliver fine.
final class SampleBufferPreviewStore: ObservableObject {
    @Published var latestImage: CGImage?
    private let ciContext = CIContext(options: nil)
    private var skip = 0

    /// Converts ~every 3rd frame to a CGImage to keep preview at ~10 fps and
    /// avoid memory pressure that could get the app killed by iOS (which
    /// would leave the camera arbitration stuck).
    func submit(_ sampleBuffer: CMSampleBuffer) {
        skip += 1
        guard skip % 3 == 0 else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        guard let cg = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        DispatchQueue.main.async { self.latestImage = cg }
    }

    func clear() {
        DispatchQueue.main.async { self.latestImage = nil }
    }
}

struct CameraPreviewUIView: View {
    @ObservedObject var store: SampleBufferPreviewStore

    var body: some View {
        if let cg = store.latestImage {
            Image(decorative: cg, scale: 1.0, orientation: .upMirrored)
                .resizable()
                .scaledToFill()
        } else {
            Color.black
        }
    }
}
