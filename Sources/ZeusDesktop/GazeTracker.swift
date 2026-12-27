import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import simd
import Vision
import ZeusCore

/// Opt-in local webcam gaze hint tracker using Apple Vision face/pupil landmarks.
/// Camera frames stay strictly in memory at ~15 Hz, are dropped immediately, and are never saved or sent.
/// Disabled by default — `start()` is never called unless the user opts in via Settings.
public final class GazeTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public static let shared = GazeTracker()

    private struct LookRecord: Sendable {
        let timestamp: TimeInterval
        let features: [Double]
    }

    private struct StoredMemory: Codable, Sendable {
        var fit: GazeFit
        var aspectRatio: Double
        var dots: [GazeFit.Sample]
        var clicks: [GazeFit.Sample]
    }

    private static let memoryDefaultsKey = "zeus.gaze.memory.v1"
    private let queue = DispatchQueue(label: "dev.danslab.zeus.gaze", qos: .utility)
    private let lock = NSLock()
    private var session: AVCaptureSession?
    private var starting: Task<Bool, Never>?
    /// False once it was switched off, so that a camera that is still starting stays off.
    private var isWanted = false
    private let requestAccess: @Sendable () async -> Bool
    private let makeSession: (@Sendable () -> AVCaptureSession?)?
    private var looks: [LookRecord] = []
    private var lastSampleTime: TimeInterval = 0
    private var memory: StoredMemory?

    private let minSampleInterval: TimeInterval = 0.06 // ~15 Hz
    private let maxLookAge: TimeInterval = 2.0
    private let maxOnlineClicks = 48

    public override convenience init() {
        self.init(requestAccess: { await AVCaptureDevice.requestAccess(for: .video) })
    }

    init(requestAccess: @escaping @Sendable () async -> Bool, makeSession: (@Sendable () -> AVCaptureSession?)? = nil) {
        self.requestAccess = requestAccess
        self.makeSession = makeSession
        super.init()
        if let data = UserDefaults.standard.data(forKey: Self.memoryDefaultsKey),
           let decoded = try? JSONDecoder().decode(StoredMemory.self, from: data),
           decoded.fit.mean.count == GazeFit.minimumScales.count {
            memory = decoded
        }
    }

    /// True when the spoken phrase uses deictic wording pointing at what the user is looking at.
    public static func isDeicticGoal(_ text: String) -> Bool {
        text.range(
            of: #"(?i)\b(this|that|these|those|here|there|pointing|looking at)\b"#,
            options: .regularExpression
        ) != nil
    }

    public var isRunning: Bool {
        lock.withLock { session != nil }
    }

    public var currentFit: GazeFit? {
        lock.withLock { memory?.fit }
    }

    public var calibrationSummary: String {
        guard let fit = currentFit else {
            return "Not calibrated"
        }
        let pct = Int((fit.medianMissFraction * 100.0).rounded())
        return "Calibrated (±\(pct)% width)"
    }

    public func captureCurrentFeatureVector(maxAge: TimeInterval = 0.5) -> [Double]? {
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            looks.last(where: { now - $0.timestamp <= maxAge })?.features
        }
    }

    public func resetCalibration() {
        lock.withLock { memory = nil }
        UserDefaults.standard.removeObject(forKey: Self.memoryDefaultsKey)
    }

    public func start() async -> Bool {
        // Whoever asks while the camera is starting gets the same answer.
        let start = lock.withLock { () -> Task<Bool, Never>? in
            isWanted = true
            if session != nil { return nil }
            if let starting { return starting }
            let task = Task {
                let isOn = await self.startCamera()
                self.lock.withLock { self.starting = nil }
                return isOn
            }
            starting = task
            return task
        }
        return await start?.value ?? true
    }

    private func startCamera() async -> Bool {
        guard await requestAccess() else { return false }
        guard !isRunning else { return true }
        guard lock.withLock({ isWanted }), let captureSession = makeSession.map({ $0() }) ?? cameraSession() else { return false }
        // The person may have switched it off in the meantime.
        let isOn = lock.withLock { () -> Bool in
            if isWanted { session = captureSession }
            return isWanted
        }
        guard isOn else { return false }
        queue.async {
            captureSession.startRunning()
        }
        return true
    }

    private func cameraSession() -> AVCaptureSession? {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera) else {
            return nil
        }

        let captureSession = AVCaptureSession()
        captureSession.sessionPreset = [.hd1280x720, .medium].first(where: { captureSession.canSetSessionPreset($0) }) ?? .medium
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard captureSession.canAddInput(input), captureSession.canAddOutput(output) else {
            return nil
        }
        captureSession.addInput(input)
        captureSession.addOutput(output)
        return captureSession
    }

    public func stop() {
        let active: AVCaptureSession? = lock.withLock {
            let s = session
            session = nil
            isWanted = false
            looks.removeAll()
            return s
        }
        if let active {
            queue.async {
                active.stopRunning()
            }
        }
    }

    public func saveCalibration(dots: [GazeFit.Sample], aspectRatio: Double, displayID: UInt32) -> GazeFit? {
        guard let fit = GazeFit.learn(samples: dots, clicks: [], aspectRatio: aspectRatio, displayID: displayID) else {
            return nil
        }
        let next = StoredMemory(fit: fit, aspectRatio: aspectRatio, dots: dots, clicks: [])
        lock.withLock { memory = next }
        persist(next)
        return fit
    }

    /// Online self-calibration: records the latest look feature vector alongside a confirmed click.
    public func recordUserClick(normalizedPoint: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let updated: StoredMemory? = lock.withLock {
            guard var mem = memory else { return nil }
            let recent = looks.filter { now - $0.timestamp <= 0.45 }
            guard let last = recent.last else { return nil }
            let sample = GazeFit.Sample(
                dot: -1,
                normalizedPoint: SIMD2<Double>(
                    min(1.0, max(0.0, Double(normalizedPoint.x))),
                    min(1.0, max(0.0, Double(normalizedPoint.y)))
                ),
                features: last.features
            )
            mem.clicks.append(sample)
            if mem.clicks.count > maxOnlineClicks {
                mem.clicks.removeFirst(mem.clicks.count - maxOnlineClicks)
            }
            if let refined = GazeFit.learn(
                samples: mem.dots,
                clicks: mem.clicks,
                aspectRatio: mem.aspectRatio,
                displayID: mem.fit.displayID
            ) {
                mem.fit = refined
            }
            memory = mem
            return mem
        }
        if let updated {
            persist(updated)
        }
    }

    /// Returns the stabilized fixation point in normalized `(0..1, 0..1)` coordinates, or `nil`.
    public func currentFixationNormalizedPoint(windowSeconds: TimeInterval = 0.8) -> CGPoint? {
        let now = ProcessInfo.processInfo.systemUptime
        let points: [SIMD2<Double>] = lock.withLock {
            guard let fit = memory?.fit else { return [] }
            return looks
                .filter { now - $0.timestamp <= windowSeconds }
                .map { fit.predictNormalized($0.features) }
        }
        guard points.count >= 2, let rest = GazeFit.fixationRest(points) else { return nil }
        return CGPoint(x: rest.x, y: rest.y)
    }

    public func currentFixationGridPoint() -> PointSpec? {
        guard let pt = currentFixationNormalizedPoint() else { return nil }
        return PointSpec(
            x: Double(pt.x) * 1000.0,
            y: Double(pt.y) * 1000.0,
            unit: .grid1000
        )
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldProcess: Bool = lock.withLock {
            guard now - lastSampleTime >= minSampleInterval else { return false }
            lastSampleTime = now
            return true
        }
        guard shouldProcess, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let face = request.results?.first,
              let features = Self.extractFeatures(from: face) else {
            return
        }

        lock.withLock {
            looks.append(LookRecord(timestamp: now, features: features))
            looks.removeAll { now - $0.timestamp > maxLookAge }
        }
    }

    private func persist(_ mem: StoredMemory) {
        if let data = try? JSONEncoder().encode(mem) {
            UserDefaults.standard.set(data, forKey: Self.memoryDefaultsKey)
        }
    }

    private static func extractFeatures(from face: VNFaceObservation) -> [Double]? {
        guard let lm = face.landmarks,
              let leftEye = lm.leftEye?.normalizedPoints, !leftEye.isEmpty,
              let rightEye = lm.rightEye?.normalizedPoints, !rightEye.isEmpty,
              let leftPupil = lm.leftPupil?.normalizedPoints.first,
              let rightPupil = lm.rightPupil?.normalizedPoints.first else {
            return nil
        }
        func centroid(_ pts: [CGPoint]) -> CGPoint {
            let sx = pts.reduce(0.0) { $0 + Double($1.x) }
            let sy = pts.reduce(0.0) { $0 + Double($1.y) }
            return CGPoint(x: sx / Double(pts.count), y: sy / Double(pts.count))
        }
        let lc = centroid(leftEye)
        let rc = centroid(rightEye)
        let faceMidX = Double(face.boundingBox.midX)
        let faceMidY = Double(face.boundingBox.midY)
        let faceW = Double(face.boundingBox.width)
        let yaw = face.yaw?.doubleValue ?? 0.0
        let pitch = face.pitch?.doubleValue ?? 0.0
        let roll = face.roll?.doubleValue ?? 0.0

        return [
            Double(leftPupil.x - lc.x),
            Double(leftPupil.y - lc.y),
            Double(rightPupil.x - rc.x),
            Double(rightPupil.y - rc.y),
            faceMidX,
            faceMidY,
            faceW,
            yaw,
            pitch,
            roll,
            Double((leftPupil.x + rightPupil.x) * 0.5 - (lc.x + rc.x) * 0.5),
        ]
    }
}
