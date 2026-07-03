import CoreGraphics
import CoreVideo
import simd
import UIKit

struct FrameMeasurements: Codable {
    // Overall PD
    var pupillaryDistance: Float = 0
    var leftPD: Float = 0
    var rightPD: Float = 0

    // Overall frame
    var dbl: Float = 0             // Distance Between Lenses (bridge)
    var frameWidth: Float = 0      // Total frame width
    var frameTilt: Float = 0       // Tilt of frame centerline (degrees)

    // Per-eye (averaged for display, but also stored individually)
    var hBox: Float = 0
    var vBox: Float = 0
    var ed: Float = 0
    var pantoscopicTilt: Float = 0 // Front tilt angle (degrees, from depth)
    var faceFormAngle: Float = 0   // Wrap angle (degrees, from depth)

    var isCalibrated: Bool = false

    var leftEye: EyeMeasurement?
    var rightEye: EyeMeasurement?
}

struct EyeMeasurement: Codable {
    var hBox: Float = 0            // Lens horizontal width
    var vBox: Float = 0            // Lens vertical height
    var ed: Float = 0              // Effective diameter
    var monoPD: Float = 0          // Monocular PD
    var pupilHeight: Float = 0     // Seg height: pupil center to lens bottom edge
    var pantoscopicTilt: Float = 0 // Per-lens front tilt (degrees)
    var faceFormAngle: Float = 0   // Per-lens wrap angle (degrees)
    var tilt: Float = 0            // Lens shape tilt from PCA (degrees)

    // Non-codable fields excluded from reports
    var bbox: CGRect = .zero
    var center: CGPoint = .zero
    var contour: [CGPoint] = []

    enum CodingKeys: String, CodingKey {
        case hBox, vBox, ed, monoPD, pupilHeight, pantoscopicTilt, faceFormAngle, tilt
    }
}

struct YOLODetection {
    var bbox: CGRect
    var confidence: Float
    var maskCoeffs: [Float]
    var mask: [[Float]]?
}

/// Snapshot of everything we need to recompute measurements from arbitrary
/// bboxes after a scan locks. Captured once, then reused by the post-lock
/// editor to support manual fine-tuning.
struct LockedScanData: Identifiable {
    let id = UUID()
    let snapshot: UIImage
    let depthMap: CVPixelBuffer?
    let intrinsics: simd_float3x3
    let imageSize: CGSize
    /// Eye bboxes in image-pixel coords, ordered by midX (leftmost first).
    let leftBBox: CGRect
    let rightBBox: CGRect
    let leftPupil: CGPoint?
    let rightPupil: CGPoint?
    let yaw: Float
    let initial: FrameMeasurements
}

// MARK: - Recompute from arbitrary bboxes

/// Median-filtered depth at one image pixel (3×3).
private func sampleDepth(pixel: CGPoint, depthMap: CVPixelBuffer, imageSize: CGSize) -> Float? {
    let depthW = CVPixelBufferGetWidth(depthMap)
    let depthH = CVPixelBufferGetHeight(depthMap)
    let cx = Int(pixel.x / imageSize.width  * CGFloat(depthW))
    let cy = Int(pixel.y / imageSize.height * CGFloat(depthH))
    guard cx >= 1, cx < depthW - 1, cy >= 1, cy < depthH - 1 else { return nil }
    CVPixelBufferLockBaseAddress(depthMap, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
    let bpr = CVPixelBufferGetBytesPerRow(depthMap)
    guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
    var samples: [Float] = []
    for dy in -1...1 {
        for dx in -1...1 {
            let d = base.advanced(by: (cy + dy) * bpr).assumingMemoryBound(to: Float32.self)[cx + dx]
            if d > 0, d < 5.0 { samples.append(d) }
        }
    }
    guard !samples.isEmpty else { return nil }
    samples.sort()
    return samples[samples.count / 2]
}

/// Pinhole unprojection of a pixel using its sampled depth.
private func unproject(pixel: CGPoint, depthMap: CVPixelBuffer, intrinsics: simd_float3x3, imageSize: CGSize) -> simd_float3? {
    guard let depth = sampleDepth(pixel: pixel, depthMap: depthMap, imageSize: imageSize) else { return nil }
    let fx = intrinsics[0][0], fy = intrinsics[1][1]
    let icx = intrinsics[2][0], icy = intrinsics[2][1]
    let u = Float(pixel.x), v = Float(pixel.y)
    return simd_float3((u - icx) * depth / fx, (v - icy) * depth / fy, depth)
}

private func eyeFromBBox(_ bbox: CGRect, depthMap: CVPixelBuffer?,
                         intrinsics: simd_float3x3, imageSize: CGSize,
                         pupil: CGPoint?) -> EyeMeasurement {
    var eye = EyeMeasurement()
    eye.bbox = bbox
    eye.center = CGPoint(x: bbox.midX, y: bbox.midY)

    if let depthMap {
        let pL = unproject(pixel: CGPoint(x: bbox.minX, y: bbox.midY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        let pR = unproject(pixel: CGPoint(x: bbox.maxX, y: bbox.midY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        let pT = unproject(pixel: CGPoint(x: bbox.midX, y: bbox.minY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        let pB = unproject(pixel: CGPoint(x: bbox.midX, y: bbox.maxY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        if let l = pL, let r = pR { eye.hBox = simd_length(simd_float2(r.x - l.x, r.y - l.y)) * 1000 }
        if let t = pT, let b = pB { eye.vBox = simd_length(simd_float2(b.x - t.x, b.y - t.y)) * 1000 }
        eye.ed = sqrt(eye.hBox * eye.hBox + eye.vBox * eye.vBox)
        if let t = pT, let b = pB {
            let dz = b.z - t.z
            let dy = simd_length(simd_float2(b.x - t.x, b.y - t.y))
            eye.pantoscopicTilt = atan2(dz, dy) * 180 / .pi
        }
        let pC = unproject(pixel: eye.center, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        let outerX = (eye.center.x < imageSize.width / 2) ? bbox.minX : bbox.maxX
        let pO = unproject(pixel: CGPoint(x: outerX, y: bbox.midY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        if let c = pC, let o = pO {
            let dz = o.z - c.z
            let dh = simd_length(simd_float2(o.x - c.x, o.y - c.y))
            eye.faceFormAngle = atan2(dz, dh) * 180 / .pi
        }
    } else {
        eye.hBox = Float(bbox.width)
        eye.vBox = Float(bbox.height)
        eye.ed = sqrt(eye.hBox * eye.hBox + eye.vBox * eye.vBox)
    }

    if let pp = pupil, let depthMap {
        let pp3d = unproject(pixel: pp, depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        let bot3d = unproject(pixel: CGPoint(x: pp.x, y: bbox.maxY), depthMap: depthMap, intrinsics: intrinsics, imageSize: imageSize)
        if let p = pp3d, let b = bot3d {
            eye.pupilHeight = simd_length(simd_float2(p.x - b.x, p.y - b.y)) * 1000
        }
    } else if let pp = pupil {
        eye.pupilHeight = Float(bbox.maxY - pp.y)
    }
    return eye
}

/// Recompute the full FrameMeasurements set from user-edited bboxes,
/// reusing the depth + intrinsics captured at lock time.
///
/// `leftBBox` is the **customer's left** lens bbox (which lives on the
/// image-RIGHT half), `rightBBox` is customer's right (image-LEFT). Spatial
/// calculations (bridge midpoint, DBL, frame width) are derived from actual
/// image positions rather than from the labels, so the math doesn't break
/// regardless of which side a labeled bbox happens to sit on.
func recomputeMeasurements(from data: LockedScanData,
                           leftBBox: CGRect, rightBBox: CGRect) -> FrameMeasurements {
    var m = FrameMeasurements()
    m.isCalibrated = data.depthMap != nil
    let cosYaw = cos(data.yaw)

    var leftEye  = eyeFromBBox(leftBBox,  depthMap: data.depthMap,
                               intrinsics: data.intrinsics, imageSize: data.imageSize,
                               pupil: data.leftPupil)
    var rightEye = eyeFromBBox(rightBBox, depthMap: data.depthMap,
                               intrinsics: data.intrinsics, imageSize: data.imageSize,
                               pupil: data.rightPupil)

    m.hBox = (leftEye.hBox + rightEye.hBox) / 2
    m.vBox = (leftEye.vBox + rightEye.vBox) / 2
    m.ed = (leftEye.ed + rightEye.ed) / 2
    m.pantoscopicTilt = (leftEye.pantoscopicTilt + rightEye.pantoscopicTilt) / 2
    m.faceFormAngle = (leftEye.faceFormAngle + rightEye.faceFormAngle) / 2

    // Resolve image-left vs image-right by actual midX so spatial math is
    // independent of the customer-perspective labels.
    let imageLeftBox  = leftBBox.midX < rightBBox.midX ? leftBBox  : rightBBox
    let imageRightBox = leftBBox.midX < rightBBox.midX ? rightBBox : leftBBox

    if let lp = data.leftPupil, let rp = data.rightPupil {
        if let depthMap = data.depthMap,
           let l = unproject(pixel: lp, depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize),
           let r = unproject(pixel: rp, depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize) {
            let totalPD = simd_length(simd_float2(r.x - l.x, r.y - l.y)) * 1000 / cosYaw
            m.pupillaryDistance = totalPD
            let bridgePx = CGPoint(x: (imageLeftBox.maxX + imageRightBox.minX) / 2,
                                   y: (imageLeftBox.midY + imageRightBox.midY) / 2)
            if let b3d = unproject(pixel: bridgePx, depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize) {
                // l/r are the customer-left/right pupils respectively.
                let rawL = simd_length(simd_float2(l.x - b3d.x, l.y - b3d.y)) * 1000
                let rawR = simd_length(simd_float2(r.x - b3d.x, r.y - b3d.y)) * 1000
                let s = rawL + rawR
                if s > 0 {
                    leftEye.monoPD  = totalPD * rawL / s
                    rightEye.monoPD = totalPD * rawR / s
                }
            }
        } else {
            m.pupillaryDistance = Float(hypot(rp.x - lp.x, rp.y - lp.y)) / cosYaw
        }
    }
    m.leftPD = leftEye.monoPD
    m.rightPD = rightEye.monoPD

    if let depthMap = data.depthMap {
        if let p1 = unproject(pixel: CGPoint(x: imageLeftBox.maxX, y: imageLeftBox.midY),
                              depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize),
           let p2 = unproject(pixel: CGPoint(x: imageRightBox.minX, y: imageRightBox.midY),
                              depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize) {
            m.dbl = simd_length(simd_float2(p2.x - p1.x, p2.y - p1.y)) * 1000
        }
        if let p1 = unproject(pixel: CGPoint(x: imageLeftBox.minX, y: imageLeftBox.midY),
                              depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize),
           let p2 = unproject(pixel: CGPoint(x: imageRightBox.maxX, y: imageRightBox.midY),
                              depthMap: depthMap, intrinsics: data.intrinsics, imageSize: data.imageSize) {
            m.frameWidth = simd_length(simd_float2(p2.x - p1.x, p2.y - p1.y)) * 1000
        }
    } else {
        m.dbl = Float(imageRightBox.minX - imageLeftBox.maxX)
        m.frameWidth = Float(imageRightBox.maxX - imageLeftBox.minX)
    }
    let dy = Float(rightEye.center.y - leftEye.center.y)
    let dx = Float(rightEye.center.x - leftEye.center.x)
    m.frameTilt = atan2(dy, dx) * 180 / .pi

    m.leftEye = leftEye
    m.rightEye = rightEye
    return m
}

/// Deep-copy a CVPixelBuffer so we can safely retain it past the ARFrame's
/// lifetime (ARKit recycles depth buffers).
func deepCopyPixelBuffer(_ src: CVPixelBuffer) -> CVPixelBuffer? {
    let w = CVPixelBufferGetWidth(src)
    let h = CVPixelBufferGetHeight(src)
    let format = CVPixelBufferGetPixelFormatType(src)
    var dst: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
    let status = CVPixelBufferCreate(nil, w, h, format, attrs as CFDictionary, &dst)
    guard status == kCVReturnSuccess, let dst else { return nil }
    CVPixelBufferLockBaseAddress(src, .readOnly)
    CVPixelBufferLockBaseAddress(dst, [])
    defer {
        CVPixelBufferUnlockBaseAddress(src, .readOnly)
        CVPixelBufferUnlockBaseAddress(dst, [])
    }
    let srcBpr = CVPixelBufferGetBytesPerRow(src)
    let dstBpr = CVPixelBufferGetBytesPerRow(dst)
    guard let srcBase = CVPixelBufferGetBaseAddress(src),
          let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }
    if srcBpr == dstBpr {
        memcpy(dstBase, srcBase, srcBpr * h)
    } else {
        for y in 0..<h {
            memcpy(dstBase.advanced(by: y * dstBpr),
                   srcBase.advanced(by: y * srcBpr),
                   min(srcBpr, dstBpr))
        }
    }
    return dst
}

