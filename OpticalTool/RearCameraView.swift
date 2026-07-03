import SwiftUI
import ARKit
import SceneKit
import CoreML
import Vision
import UIKit
import CoreImage

/// Face alignment state for guiding the user
enum FaceAlignmentState: Equatable {
    case noFace
    case yawLeft       // Turn head right (face is looking left)
    case yawRight      // Turn head left (face is looking right)
    case rollLeft      // Tilt head right (face is tilted left)
    case rollRight     // Tilt head left (face is tilted right)
    case pitchUp       // Looking up - tell user to lower head
    case pitchDown     // Looking down - tell user to raise head
    case aligned       // Face is straight - reading allowed
}

struct RearCameraView: UIViewRepresentable {
    @Binding var measurements: FrameMeasurements?
    @Binding var isDetecting: Bool
    @Binding var faceAlignment: FaceAlignmentState
    @Binding var rearStabilityProgress: Double
    @Binding var lockedMeasurements: FrameMeasurements?
    var onSnapshot: ((UIImage) -> Void)?
    /// Fires once per lock with everything needed to support manual bbox edits.
    var onLock: ((LockedScanData) -> Void)?

    func makeUIView(context: Context) -> ARSCNView {
        let arView = ARSCNView()
        arView.session.delegate = context.coordinator
        arView.scene = SCNScene()
        arView.automaticallyUpdatesLighting = true
        arView.rendersContinuously = true
        context.coordinator.arView = arView

        let config = ARWorldTrackingConfiguration()
        config.isLightEstimationEnabled = true
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        arView.session.run(config)

        return arView
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        // Detect remeasure: lockedMeasurements became nil → reset
        if lockedMeasurements == nil && context.coordinator.wasLocked {
            context.coordinator.resetStability()
        }
        context.coordinator.wasLocked = (lockedMeasurements != nil)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    // MARK: - Coordinator

    class Coordinator: NSObject, ARSessionDelegate {
        let parent: RearCameraView
        weak var arView: ARSCNView?
        private var overlayLayer: CAShapeLayer?
        private let ciContext = CIContext()

        private var isProcessing = false
        private var frameSkip = 0
        private let processEveryN = 3
        private let minConfidence: Float = 0.85
        // Minimum / maximum plausible single-lens horizontal box (mm).
        private let hBoxMinMM: Float = 20
        private let hBoxMaxMM: Float = 70
        private var lastLeftPupilPx: CGPoint?
        private var lastRightPupilPx: CGPoint?

        // Pose thresholds (radians) — ±1°. Per-axis EMA below absorbs the
        // ~0.5° per-frame noise from Vision so we don't flicker around the
        // boundary.
        private let yawThreshold:   Float = 0.0175
        private let rollThreshold:  Float = 0.0175
        private let pitchThreshold: Float = 0.0175

        // EMA-smoothed pose values; reset whenever the face is lost.
        private var smoothedYaw:   Float = 0
        private var smoothedRoll:  Float = 0
        private var smoothedPitch: Float = 0
        private var poseInitialized = false
        private let poseAlpha: Float = 0.4

        // Stability tracking
        var wasLocked = false
        private var alignedStartTime: TimeInterval?
        private let readingDelay: TimeInterval = 1.0  // Start reading after 1s aligned
        private let lockDelay: TimeInterval = 4.0     // Lock after 4s total (1s stabilize + 3s measure)
        private var sampleBuffer: [FrameMeasurements] = []

        private lazy var yoloModel: VNCoreMLModel? = {
            guard let ml = try? segfullv3n(configuration: {
                let c = MLModelConfiguration()
                c.computeUnits = .all
                return c
            }()).model else { return nil }
            return try? VNCoreMLModel(for: ml)
        }()

        init(_ parent: RearCameraView) {
            self.parent = parent
        }

        func resetStability() {
            alignedStartTime = nil
            sampleBuffer.removeAll()
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            frameSkip += 1
            guard frameSkip % processEveryN == 0, !isProcessing else { return }
            // Already locked — don't process
            if parent.lockedMeasurements != nil { return }
            isProcessing = true

            let pixelBuffer = frame.capturedImage
            let intrinsics = frame.camera.intrinsics
            let imageW = CVPixelBufferGetWidth(pixelBuffer)
            let imageH = CVPixelBufferGetHeight(pixelBuffer)
            let imageSize = CGSize(width: imageW, height: imageH)
            let depthMap = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap
            let now = CACurrentMediaTime()

            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                guard let self else { return }
                defer { self.isProcessing = false }

                // Run YOLO
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
                guard let model = self.yoloModel else { return }

                var detections: [YOLODetection] = []
                let yoloReq = VNCoreMLRequest(model: model) { req, _ in
                    guard let results = req.results as? [VNCoreMLFeatureValueObservation] else { return }
                    var detArray: MLMultiArray?
                    var protoArray: MLMultiArray?
                    for obs in results {
                        guard let ma = obs.featureValue.multiArrayValue else { continue }
                        let shape = ma.shape.map(\.intValue)
                        if shape.count == 3 && shape[2] > 1000 { detArray = ma }
                        else if shape.count == 4 && shape[1] == 32 { protoArray = ma }
                    }
                    guard let da = detArray else { return }
                    detections = self.parseDetections(from: da, threshold: self.minConfidence)
                    detections = self.nms(detections, iouThreshold: 0.45)
                    detections = detections.filter {
                        $0.confidence >= self.minConfidence &&
                        $0.bbox.width  > 30 && $0.bbox.width  < 350 &&
                        $0.bbox.height > 20 && $0.bbox.height < 300
                    }
                    // Keep at most the two highest-confidence detections (left + right lens)
                    detections = Array(detections.sorted { $0.confidence > $1.confidence }.prefix(2))
                    if let proto = protoArray {
                        for i in 0..<detections.count {
                            detections[i].mask = self.computeMask(
                                coeffs: detections[i].maskCoeffs, proto: proto, bbox: detections[i].bbox
                            )
                        }
                    }
                }
                yoloReq.imageCropAndScaleOption = .scaleFill
                try? handler.perform([yoloReq])

                // Run face detection
                let faceReq = VNDetectFaceLandmarksRequest()
                try? handler.perform([faceReq])
                let faceObs = faceReq.results?.first

                // Check face alignment
                let alignment = self.checkAlignment(face: faceObs)

                // Compute raw measurements (no smoothing, no correction)
                let raw = self.computeMeasurements(
                    detections: detections, faceObservation: faceObs,
                    depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize
                )

                // Validate raw before deciding whether to smooth
                let rawValid: Bool = {
                    guard let l = raw.leftEye, let r = raw.rightEye else { return false }
                    guard l.hBox > self.hBoxMinMM, l.hBox < self.hBoxMaxMM,
                          r.hBox > self.hBoxMinMM, r.hBox < self.hBoxMaxMM else { return false }
                    let avgH = (l.hBox + r.hBox) / 2
                    if abs(l.hBox - r.hBox) / avgH > 0.30 { return false }
                    let yDiff = abs(l.center.y - r.center.y)
                    let xSpan = abs(r.center.x - l.center.x)
                    if xSpan > 0 && yDiff / xSpan > 0.20 { return false }
                    return true
                }()

                // Stability state machine
                var progress: Double = 0
                var locked: FrameMeasurements? = nil
                let bothEyesValid = rawValid

                if alignment == .aligned && bothEyesValid {
                    if self.alignedStartTime == nil {
                        self.alignedStartTime = now
                        self.sampleBuffer.removeAll()
                    }
                    let elapsed = now - self.alignedStartTime!

                    if elapsed < self.readingDelay {
                        // Stabilizing phase: progress = -1 sentinel
                        progress = -1.0
                    } else {
                        // Measuring phase: progress 0→1
                        let measureElapsed = elapsed - self.readingDelay
                        let measureDuration = self.lockDelay - self.readingDelay
                        progress = min(measureElapsed / measureDuration, 1.0)
                        self.sampleBuffer.append(raw)
                    }

                    // After lockDelay, lock with averaged samples
                    if elapsed >= self.lockDelay && !self.sampleBuffer.isEmpty {
                        locked = self.averageMeasurements(self.sampleBuffer)
                        // Haptic feedback + snapshot (including overlay)
                        // Capture everything needed for post-lock manual edit.
                        // Use the RAW camera pixel buffer (not the ARSCNView
                        // screen capture) so the editor's backdrop is in the
                        // same coordinate space as the bboxes and contains no
                        // baked-in overlay graphics.
                        //
                        // L/R labels are CUSTOMER-perspective. Customer's right
                        // eye sits on the camera-left side of the image and
                        // vice versa, so we swap when packaging.
                        let lockedFaceYaw = Float(faceObs?.yaw?.doubleValue ?? 0)
                        let depthCopy = depthMap.flatMap { deepCopyPixelBuffer($0) }
                        let sortedDets = detections.sorted { $0.bbox.midX < $1.bbox.midX }
                        let imageLeftBB = sortedDets.indices.contains(0)
                            ? self.yoloToImage(bbox: sortedDets[0].bbox, imageSize: imageSize)
                            : .zero
                        let imageRightBB = sortedDets.indices.contains(1)
                            ? self.yoloToImage(bbox: sortedDets[1].bbox, imageSize: imageSize)
                            : .zero
                        let leftBB  = imageRightBB   // customer's left = image-right
                        let rightBB = imageLeftBB    // customer's right = image-left
                        let leftPupilCaptured  = self.lastRightPupilPx  // customer's left pupil = image-right
                        let rightPupilCaptured = self.lastLeftPupilPx   // customer's right pupil = image-left
                        let lockedFinal = locked!

                        let cleanSnapshot: UIImage? = {
                            let ci = CIImage(cvPixelBuffer: pixelBuffer)
                            guard let cg = self.ciContext.createCGImage(ci, from: ci.extent) else { return nil }
                            return UIImage(cgImage: cg)
                        }()

                        DispatchQueue.main.async {
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.success)
                            guard let snapshot = cleanSnapshot else { return }
                            self.parent.onSnapshot?(snapshot)
                            let data = LockedScanData(
                                snapshot: snapshot,
                                depthMap: depthCopy,
                                intrinsics: intrinsics,
                                imageSize: imageSize,
                                leftBBox: leftBB,
                                rightBBox: rightBB,
                                leftPupil: leftPupilCaptured,
                                rightPupil: rightPupilCaptured,
                                yaw: lockedFaceYaw,
                                initial: lockedFinal
                            )
                            self.parent.onLock?(data)
                        }
                    }
                } else {
                    self.alignedStartTime = nil
                    self.sampleBuffer.removeAll()
                }

                DispatchQueue.main.async {
                    self.parent.measurements = raw
                    self.parent.isDetecting = !detections.isEmpty
                    self.parent.faceAlignment = alignment
                    self.parent.rearStabilityProgress = progress
                    if let locked {
                        self.parent.lockedMeasurements = locked
                    }
                    self.updateOverlay(detections: detections, imageSize: imageSize,
                                       leftPupil: self.lastLeftPupilPx, rightPupil: self.lastRightPupilPx)
                }
            }
        }

        // MARK: - Face Alignment Check

        private func checkAlignment(face: VNFaceObservation?) -> FaceAlignmentState {
            guard let face else {
                poseInitialized = false
                smoothedYaw = 0; smoothedRoll = 0; smoothedPitch = 0
                return .noFace
            }

            let rawYaw   = Float(face.yaw?.doubleValue   ?? 0)
            let rawRoll  = Float(face.roll?.doubleValue  ?? 0)
            let rawPitch = Float(face.pitch?.doubleValue ?? 0)

            if !poseInitialized {
                smoothedYaw = rawYaw
                smoothedRoll = rawRoll
                smoothedPitch = rawPitch
                poseInitialized = true
            } else {
                let a = poseAlpha
                smoothedYaw   = a * rawYaw   + (1 - a) * smoothedYaw
                smoothedRoll  = a * rawRoll  + (1 - a) * smoothedRoll
                smoothedPitch = a * rawPitch + (1 - a) * smoothedPitch
            }

            if abs(smoothedYaw) > yawThreshold {
                return smoothedYaw > 0 ? .yawRight : .yawLeft
            }
            if abs(smoothedRoll) > rollThreshold {
                return smoothedRoll > 0 ? .rollRight : .rollLeft
            }
            if abs(smoothedPitch) > pitchThreshold {
                return smoothedPitch > 0 ? .pitchUp : .pitchDown
            }
            return .aligned
        }

        // MARK: - Measurements

        private func computeMeasurements(
            detections: [YOLODetection],
            faceObservation: VNFaceObservation?,
            depthMap: CVPixelBuffer?,
            intrinsics: simd_float3x3,
            imageSize: CGSize
        ) -> FrameMeasurements {
            var m = FrameMeasurements()
            guard !detections.isEmpty else { return m }

            let hasDepth = depthMap != nil
            if hasDepth { m.isCalibrated = true }

            let sorted = detections.sorted { $0.bbox.midX < $1.bbox.midX }

            // Get pupil positions for per-eye matching and PD
            var leftPupilPx: CGPoint?, rightPupilPx: CGPoint?
            defer {
                lastLeftPupilPx = leftPupilPx
                lastRightPupilPx = rightPupilPx
            }
            var yaw: Float = 0

            if let face = faceObservation, let lm = face.landmarks {
                let bb = face.boundingBox
                yaw = Float(face.yaw?.doubleValue ?? 0)
                if let lp = lm.leftPupil?.normalizedPoints.first {
                    leftPupilPx = visionToImagePixel(point: lp, faceBBox: bb, imageSize: imageSize)
                }
                if let rp = lm.rightPupil?.normalizedPoints.first {
                    rightPupilPx = visionToImagePixel(point: rp, faceBBox: bb, imageSize: imageSize)
                }
            }
            let cosYaw = cos(yaw)

            // Build per-eye measurements using the YOLO bbox edges directly.
            var eyes: [EyeMeasurement] = []
            for det in sorted {
                let imgBBox = yoloToImage(bbox: det.bbox, imageSize: imageSize)
                var eye = EyeMeasurement()
                eye.bbox = imgBBox
                eye.center = CGPoint(x: imgBBox.midX, y: imgBBox.midY)

                if let depthMap {
                    let pL = unproject(pixel: CGPoint(x: imgBBox.minX, y: imgBBox.midY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    let pR = unproject(pixel: CGPoint(x: imgBBox.maxX, y: imgBBox.midY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    let pT = unproject(pixel: CGPoint(x: imgBBox.midX, y: imgBBox.minY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    let pB = unproject(pixel: CGPoint(x: imgBBox.midX, y: imgBBox.maxY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    if let l = pL, let r = pR {
                        eye.hBox = simd_length(simd_float2(r.x - l.x, r.y - l.y)) * 1000
                    }
                    if let t = pT, let b = pB {
                        eye.vBox = simd_length(simd_float2(b.x - t.x, b.y - t.y)) * 1000
                    }
                    eye.ed = sqrt(eye.hBox * eye.hBox + eye.vBox * eye.vBox)

                    if let t = pT, let b = pB {
                        let dz = b.z - t.z
                        let dy = simd_length(simd_float2(b.x - t.x, b.y - t.y))
                        eye.pantoscopicTilt = atan2(dz, dy) * 180 / .pi
                    }

                    let pC = unproject(pixel: eye.center, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    let outerX = (eye.center.x < imageSize.width / 2) ? imgBBox.minX : imgBBox.maxX
                    let pO = unproject(pixel: CGPoint(x: outerX, y: imgBBox.midY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    if let c = pC, let o = pO {
                        let dz = o.z - c.z
                        let dh = simd_length(simd_float2(o.x - c.x, o.y - c.y))
                        eye.faceFormAngle = atan2(dz, dh) * 180 / .pi
                    }
                } else {
                    eye.hBox = Float(imgBBox.width)
                    eye.vBox = Float(imgBBox.height)
                    eye.ed = sqrt(eye.hBox * eye.hBox + eye.vBox * eye.vBox)
                }

                if hasDepth && (eye.hBox < hBoxMinMM || eye.hBox > hBoxMaxMM) { continue }

                let pupilPx: CGPoint?
                if imgBBox.midX < imageSize.width / 2 {
                    pupilPx = leftPupilPx
                } else {
                    pupilPx = rightPupilPx
                }
                if let pp = pupilPx, let depthMap {
                    let pp3d = unproject(pixel: pp, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    let bot3d = unproject(pixel: CGPoint(x: pp.x, y: imgBBox.maxY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    if let p = pp3d, let b = bot3d {
                        eye.pupilHeight = simd_length(simd_float2(p.x - b.x, p.y - b.y)) * 1000
                    }
                } else if let pp = pupilPx {
                    eye.pupilHeight = Float(imgBBox.maxY - pp.y)
                }

                // Mask contour for PCA shape tilt (single lightweight use of mask)
                if let mask = det.mask {
                    var points: [CGPoint] = []
                    let mH = mask.count, mW = mask.first?.count ?? 0
                    for y in 1..<(mH - 1) {
                        for x in 1..<(mW > 1 ? mW - 1 : 0) {
                            guard mask[y][x] > 0.5 else { continue }
                            if mask[y-1][x] <= 0.5 || mask[y+1][x] <= 0.5 ||
                               mask[y][x-1] <= 0.5 || mask[y][x+1] <= 0.5 {
                                let yoloPt = CGPoint(
                                    x: det.bbox.origin.x + CGFloat(x) / CGFloat(mW) * det.bbox.width,
                                    y: det.bbox.origin.y + CGFloat(y) / CGFloat(mH) * det.bbox.height
                                )
                                points.append(yoloToImage(point: yoloPt, imageSize: imageSize))
                            }
                        }
                    }
                    eye.contour = points
                    if points.count > 10 { eye.tilt = pcaTilt(points: points) }
                }

                eyes.append(eye)
            }

            guard !eyes.isEmpty else { return m }

            // Averaged values
            m.hBox = eyes.map(\.hBox).reduce(0, +) / Float(eyes.count)
            m.vBox = eyes.map(\.vBox).reduce(0, +) / Float(eyes.count)
            m.ed = eyes.map(\.ed).reduce(0, +) / Float(eyes.count)
            m.pantoscopicTilt = eyes.map(\.pantoscopicTilt).reduce(0, +) / Float(eyes.count)
            m.faceFormAngle = eyes.map(\.faceFormAngle).reduce(0, +) / Float(eyes.count)

            // Overall PD + per-eye mono PD (using bridge midpoint, constrained L+R = total)
            if let lp = leftPupilPx, let rp = rightPupilPx {
                if let depthMap {
                    let l3d = unproject(pixel: lp, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    let r3d = unproject(pixel: rp, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
                    if let l = l3d, let r = r3d {
                        let totalPD = simd_length(simd_float2(r.x - l.x, r.y - l.y)) * 1000 / cosYaw
                        m.pupillaryDistance = totalPD

                        // Bridge midpoint from inner bbox edges
                        if eyes.count >= 2 {
                            let bridgePx = CGPoint(x: (eyes[0].bbox.maxX + eyes[1].bbox.minX) / 2,
                                                   y: (eyes[0].bbox.midY + eyes[1].bbox.midY) / 2)
                            if let b3d = unproject(pixel: bridgePx, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize) {
                                let rawL = simd_length(simd_float2(l.x - b3d.x, l.y - b3d.y)) * 1000
                                let rawR = simd_length(simd_float2(r.x - b3d.x, r.y - b3d.y)) * 1000
                                let rawSum = rawL + rawR
                                if rawSum > 0 {
                                    // Constrain: mono_L + mono_R = total_PD
                                    eyes[0].monoPD = totalPD * rawL / rawSum
                                    eyes[1].monoPD = totalPD * rawR / rawSum
                                }
                            }
                        } else {
                            eyes[0].monoPD = totalPD / 2
                        }
                    }
                } else {
                    m.pupillaryDistance = Float(hypot(rp.x - lp.x, rp.y - lp.y)) / cosYaw
                    if eyes.count >= 2 {
                        let bridgePx = CGPoint(x: (eyes[0].bbox.maxX + eyes[1].bbox.minX) / 2,
                                               y: (eyes[0].bbox.midY + eyes[1].bbox.midY) / 2)
                        let rawL = Float(hypot(lp.x - bridgePx.x, lp.y - bridgePx.y))
                        let rawR = Float(hypot(rp.x - bridgePx.x, rp.y - bridgePx.y))
                        let rawSum = rawL + rawR
                        if rawSum > 0 {
                            eyes[0].monoPD = m.pupillaryDistance * rawL / rawSum
                            eyes[1].monoPD = m.pupillaryDistance * rawR / rawSum
                        }
                    }
                }
            }
            // Assign left/right using CUSTOMER perspective. eyes[0] is the
            // image-leftmost detection (= customer's right), eyes[1] is
            // image-rightmost (= customer's left).
            if eyes.count >= 2 {
                m.leftEye  = eyes[1]   // customer's left
                m.rightEye = eyes[0]   // customer's right
                m.leftPD   = eyes[1].monoPD
                m.rightPD  = eyes[0].monoPD
            } else if eyes.count == 1 {
                // Single-eye detection — guess side from image position.
                let onCustomerLeft = eyes[0].center.x > imageSize.width / 2
                if onCustomerLeft {
                    m.leftEye = eyes[0]; m.leftPD = eyes[0].monoPD
                } else {
                    m.rightEye = eyes[0]; m.rightPD = eyes[0].monoPD
                }
            }

            // DBL and frame width (between two lenses) — bbox edges
            if eyes.count >= 2 {
                if let depthMap {
                    let iL = CGPoint(x: eyes[0].bbox.maxX, y: eyes[0].bbox.midY)
                    let iR = CGPoint(x: eyes[1].bbox.minX, y: eyes[1].bbox.midY)
                    if let p1 = unproject(pixel: iL, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize),
                       let p2 = unproject(pixel: iR, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize) {
                        m.dbl = simd_length(simd_float2(p2.x - p1.x, p2.y - p1.y)) * 1000
                    }
                    let oL = CGPoint(x: eyes[0].bbox.minX, y: eyes[0].bbox.midY)
                    let oR = CGPoint(x: eyes[1].bbox.maxX, y: eyes[1].bbox.midY)
                    if let p1 = unproject(pixel: oL, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize),
                       let p2 = unproject(pixel: oR, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize) {
                        m.frameWidth = simd_length(simd_float2(p2.x - p1.x, p2.y - p1.y)) * 1000
                    }
                } else {
                    m.dbl = Float(eyes[1].bbox.minX - eyes[0].bbox.maxX)
                    m.frameWidth = Float(eyes[1].bbox.maxX - eyes[0].bbox.minX)
                }
                let dy = Float(eyes[1].center.y - eyes[0].center.y)
                let dx = Float(eyes[1].center.x - eyes[0].center.x)
                m.frameTilt = atan2(dy, dx) * 180 / .pi
            }

            return m
        }

        // MARK: - Average Samples for Lock

        private func averageMeasurements(_ samples: [FrameMeasurements]) -> FrameMeasurements {
            guard !samples.isEmpty else { return FrameMeasurements() }
            var r = FrameMeasurements()
            let n = Float(samples.count)
            r.hBox = samples.map(\.hBox).reduce(0,+) / n
            r.vBox = samples.map(\.vBox).reduce(0,+) / n
            r.ed = samples.map(\.ed).reduce(0,+) / n
            r.dbl = samples.map(\.dbl).reduce(0,+) / n
            r.frameWidth = samples.map(\.frameWidth).reduce(0,+) / n
            r.pantoscopicTilt = samples.map(\.pantoscopicTilt).reduce(0,+) / n
            r.faceFormAngle = samples.map(\.faceFormAngle).reduce(0,+) / n
            r.frameTilt = samples.map(\.frameTilt).reduce(0,+) / n
            r.pupillaryDistance = samples.map(\.pupillaryDistance).reduce(0,+) / n
            r.leftPD = samples.map(\.leftPD).reduce(0,+) / n
            r.rightPD = samples.map(\.rightPD).reduce(0,+) / n
            r.isCalibrated = samples.last?.isCalibrated ?? false
            r.leftEye = averageEye(samples.compactMap(\.leftEye))
            r.rightEye = averageEye(samples.compactMap(\.rightEye))
            return r
        }

        private func averageEye(_ eyes: [EyeMeasurement]) -> EyeMeasurement? {
            guard !eyes.isEmpty else { return nil }
            var e = EyeMeasurement()
            let n = Float(eyes.count)
            e.hBox = eyes.map(\.hBox).reduce(0,+) / n
            e.vBox = eyes.map(\.vBox).reduce(0,+) / n
            e.ed = eyes.map(\.ed).reduce(0,+) / n
            e.monoPD = eyes.map(\.monoPD).reduce(0,+) / n
            e.pupilHeight = eyes.map(\.pupilHeight).reduce(0,+) / n
            e.pantoscopicTilt = eyes.map(\.pantoscopicTilt).reduce(0,+) / n
            e.faceFormAngle = eyes.map(\.faceFormAngle).reduce(0,+) / n
            e.tilt = eyes.map(\.tilt).reduce(0,+) / n
            e.bbox = eyes.last?.bbox ?? .zero
            e.center = eyes.last?.center ?? .zero
            e.contour = eyes.last?.contour ?? []
            return e
        }

        // MARK: - Coordinate Transforms

        /// Convert YOLO 640x640 bbox to camera image pixel coords
        private func yoloToImage(bbox: CGRect, imageSize: CGSize) -> CGRect {
            let sx = imageSize.width / 640.0
            let sy = imageSize.height / 640.0
            return CGRect(x: bbox.origin.x * sx, y: bbox.origin.y * sy,
                          width: bbox.width * sx, height: bbox.height * sy)
        }

        /// Convert YOLO 640x640 point to camera image pixel coords
        private func yoloToImage(point: CGPoint, imageSize: CGSize) -> CGPoint {
            let sx = imageSize.width / 640.0
            let sy = imageSize.height / 640.0
            return CGPoint(x: point.x * sx, y: point.y * sy)
        }

        /// Convert camera image pixel coord to ARSCNView coord (aspect fill)
        private func imageToView(point: CGPoint, imageSize: CGSize, viewSize: CGSize) -> CGPoint {
            let fillScale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
            let offsetX = (imageSize.width * fillScale - viewSize.width) / 2.0
            let offsetY = (imageSize.height * fillScale - viewSize.height) / 2.0
            return CGPoint(x: point.x * fillScale - offsetX, y: point.y * fillScale - offsetY)
        }

        /// Convert camera image pixel rect to ARSCNView rect
        private func imageToView(rect: CGRect, imageSize: CGSize, viewSize: CGSize) -> CGRect {
            let origin = imageToView(point: rect.origin, imageSize: imageSize, viewSize: viewSize)
            let corner = imageToView(point: CGPoint(x: rect.maxX, y: rect.maxY), imageSize: imageSize, viewSize: viewSize)
            return CGRect(x: origin.x, y: origin.y, width: corner.x - origin.x, height: corner.y - origin.y)
        }

        private func visionToImagePixel(point: CGPoint, faceBBox: CGRect, imageSize: CGSize) -> CGPoint {
            let normX = faceBBox.origin.x + point.x * faceBBox.width
            let normY = faceBBox.origin.y + point.y * faceBBox.height
            return CGPoint(x: normX * imageSize.width, y: (1 - normY) * imageSize.height)
        }

        // MARK: - Depth Unprojection (median 3x3 sampling for robustness)

        private func unproject(pixel: CGPoint, depthMap: CVPixelBuffer, intrinsics: simd_float3x3, imageSize: CGSize) -> simd_float3? {
            let depthW = CVPixelBufferGetWidth(depthMap)
            let depthH = CVPixelBufferGetHeight(depthMap)
            let cx = Int(pixel.x / imageSize.width * CGFloat(depthW))
            let cy = Int(pixel.y / imageSize.height * CGFloat(depthH))
            guard cx >= 1, cx < depthW - 1, cy >= 1, cy < depthH - 1 else { return nil }

            CVPixelBufferLockBaseAddress(depthMap, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
            let bpr = CVPixelBufferGetBytesPerRow(depthMap)
            guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }

            // Sample 3x3 neighborhood, take median
            var samples: [Float] = []
            for dy in -1...1 {
                for dx in -1...1 {
                    let d = base.advanced(by: (cy + dy) * bpr).assumingMemoryBound(to: Float32.self)[cx + dx]
                    if d > 0, d < 5.0 { samples.append(d) }
                }
            }
            guard !samples.isEmpty else { return nil }
            samples.sort()
            let depth = samples[samples.count / 2] // median

            let fx = intrinsics[0][0], fy = intrinsics[1][1]
            let icx = intrinsics[2][0], icy = intrinsics[2][1]
            let u = Float(pixel.x), v = Float(pixel.y)
            return simd_float3((u - icx) * depth / fx, (v - icy) * depth / fy, depth)
        }

        // MARK: - YOLO

        private func parseDetections(from ma: MLMultiArray, threshold: Float) -> [YOLODetection] {
            let shape = ma.shape.map(\.intValue)
            guard shape.count == 3 else { return [] }
            let nFeat = shape[1], nPred = shape[2], nMask = nFeat - 5
            let st = ma.strides.map(\.intValue)
            let ptr = ma.dataPointer.bindMemory(to: Float.self, capacity: ma.count)
            var dets: [YOLODetection] = []
            // Empirical correction for model top-edge bias: extend the top of the
            // predicted bbox upward by a small fraction of the box height. The
            // segfullv3n model tends to under-predict the upper rim of the lens.
            let topEdgeAdjust: Float = 0.04
            for i in 0..<nPred {
                let conf = ptr[4 * st[1] + i * st[2]]
                guard conf > threshold else { continue }
                let cx = ptr[0 * st[1] + i * st[2]], cy = ptr[1 * st[1] + i * st[2]]
                let w = ptr[2 * st[1] + i * st[2]], h = ptr[3 * st[1] + i * st[2]]
                var coeffs = [Float](repeating: 0, count: nMask)
                for j in 0..<nMask { coeffs[j] = ptr[(5+j) * st[1] + i * st[2]] }
                let topPad = h * topEdgeAdjust
                let y = (cy - h / 2) - topPad
                let newH = h + topPad
                dets.append(YOLODetection(
                    bbox: CGRect(x: CGFloat(cx - w / 2), y: CGFloat(y), width: CGFloat(w), height: CGFloat(newH)),
                    confidence: conf, maskCoeffs: coeffs
                ))
            }
            return dets
        }

        private func nms(_ dets: [YOLODetection], iouThreshold: Float) -> [YOLODetection] {
            let sorted = dets.sorted { $0.confidence > $1.confidence }
            var keep: [YOLODetection] = []
            for d in sorted { if keep.allSatisfy({ iou(d.bbox, $0.bbox) <= iouThreshold }) { keep.append(d) } }
            return keep
        }

        private func iou(_ a: CGRect, _ b: CGRect) -> Float {
            let i = a.intersection(b); guard !i.isNull else { return 0 }
            let ia = Float(i.width * i.height)
            return ia / (Float(a.width*a.height + b.width*b.height) - ia)
        }

        private func computeMask(coeffs: [Float], proto: MLMultiArray, bbox: CGRect) -> [[Float]] {
            let shape = proto.shape.map(\.intValue)
            let nP = shape[1], mH = shape[2], mW = shape[3]
            let st = proto.strides.map(\.intValue)
            let ptr = proto.dataPointer.bindMemory(to: Float.self, capacity: proto.count)
            let sx = Float(mW)/640, sy = Float(mH)/640
            let x1 = max(0, Int(Float(bbox.minX)*sx)), y1 = max(0, Int(Float(bbox.minY)*sy))
            let x2 = min(mW-1, Int(Float(bbox.maxX)*sx)), y2 = min(mH-1, Int(Float(bbox.maxY)*sy))
            var result = [[Float]](repeating: [Float](repeating: 0, count: x2-x1+1), count: y2-y1+1)
            for y in y1...y2 { for x in x1...x2 {
                var v: Float = 0
                for p in 0..<nP { v += coeffs[p] * ptr[p*st[1] + y*st[2] + x*st[3]] }
                result[y-y1][x-x1] = 1/(1+exp(-v))
            }}
            return result
        }

        private func pcaTilt(points: [CGPoint]) -> Float {
            let n = Float(points.count)
            let mx = points.map { Float($0.x) }.reduce(0,+) / n
            let my = points.map { Float($0.y) }.reduce(0,+) / n
            var cxx: Float = 0, cxy: Float = 0, cyy: Float = 0
            for p in points { let dx = Float(p.x)-mx, dy = Float(p.y)-my; cxx += dx*dx; cxy += dx*dy; cyy += dy*dy }
            return 0.5 * atan2(2*cxy, cxx-cyy) * 180 / .pi
        }

        // MARK: - Overlay

        private func updateOverlay(detections: [YOLODetection], imageSize: CGSize,
                                    leftPupil: CGPoint?, rightPupil: CGPoint?) {
            guard let arView else { return }
            if overlayLayer == nil {
                let layer = CAShapeLayer()
                layer.fillColor = UIColor.appAccent.withAlphaComponent(0.10).cgColor
                layer.strokeColor = UIColor.appAccent.cgColor
                layer.lineWidth = 2
                arView.layer.addSublayer(layer)
                overlayLayer = layer
            }
            overlayLayer?.frame = arView.bounds
            let path = CGMutablePath()
            let viewSize = arView.bounds.size

            let sorted = detections.sorted { $0.bbox.midX < $1.bbox.midX }
            for (i, det) in sorted.enumerated() {
                let imgRect = yoloToImage(bbox: det.bbox, imageSize: imageSize)
                let r = imageToView(rect: imgRect, imageSize: imageSize, viewSize: viewSize)
                path.addRoundedRect(in: r, cornerWidth: 6, cornerHeight: 6)

                let pupilPx = (i == 0) ? leftPupil : rightPupil
                let crossSize: CGFloat = 12
                if let pp = pupilPx {
                    let vp = imageToView(point: pp, imageSize: imageSize, viewSize: viewSize)
                    path.move(to: CGPoint(x: vp.x - crossSize, y: vp.y))
                    path.addLine(to: CGPoint(x: vp.x + crossSize, y: vp.y))
                    path.move(to: CGPoint(x: vp.x, y: vp.y - crossSize))
                    path.addLine(to: CGPoint(x: vp.x, y: vp.y + crossSize))
                    path.addEllipse(in: CGRect(x: vp.x - 3, y: vp.y - 3, width: 6, height: 6))
                } else {
                    let cx = r.midX, cy = r.midY
                    path.move(to: CGPoint(x: cx - crossSize, y: cy))
                    path.addLine(to: CGPoint(x: cx + crossSize, y: cy))
                    path.move(to: CGPoint(x: cx, y: cy - crossSize))
                    path.addLine(to: CGPoint(x: cx, y: cy + crossSize))
                }
            }
            overlayLayer?.path = detections.isEmpty ? nil : path
        }
    }
}
