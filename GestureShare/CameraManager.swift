import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

/// Camera capture with a single long-lived AVCaptureSession. Re-used across
/// starts/stops (not destroyed) to avoid thrashing avconferenced on iPadOS,
/// which was previously causing that daemon to OOM and lock the entire
/// camera subsystem system-wide. Lifecycle observers release the camera on
/// backgrounding so iOS doesn't accumulate "camera-in-background" strikes.
final class CameraManager: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "gestureshare.camera.queue")
    private var configured = false

    @Published var statusText: String = "idle"

    var onSampleBuffer: ((CMSampleBuffer) -> Void)?

    override init() {
        super.init()
        #if os(iOS)
        NotificationCenter.default.addObserver(
            self, selector: #selector(releaseOnLifecycle),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(releaseOnLifecycle),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(releaseOnLifecycle),
            name: UIApplication.willTerminateNotification, object: nil)
        #endif
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        queue.sync {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    #if os(iOS)
    @objc private func releaseOnLifecycle() { stop() }
    #endif

    // MARK: - Public API

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard granted, let self else { return }
            self.queue.async {
                if !self.configured { self.configureOnce() }
                if !self.session.isRunning { self.session.startRunning() }
                let running = self.session.isRunning
                DispatchQueue.main.async {
                    self.statusText = running ? "running" : "start-failed"
                }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            DispatchQueue.main.async { self.statusText = "stopped" }
        }
    }

    // MARK: - One-time configuration

    private func configureOnce() {
        session.beginConfiguration()
        session.sessionPreset = .medium

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera,
                                                   for: .video,
                                                   position: .front)
                  ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.statusText = "no device" }
            return
        }
        session.addInput(input)

        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }

        // Intentionally NOT setting isMultitaskingCameraAccessEnabled: that
        // flag puts avconferenced into a heavier allocation path that leaked
        // to ~300 MB and triggered a system-wide camera lockout on iPadOS 27.
        // Clutch requires the app to be the foreground full-screen app.

        session.commitConfiguration()
        configured = true
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        onSampleBuffer?(sampleBuffer)
    }
}
