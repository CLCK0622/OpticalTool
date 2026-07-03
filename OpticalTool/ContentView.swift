import SwiftUI

// MARK: - Theme

extension Color {
    /// LensRuler accent — derived from the app icon orange (#DD5519).
    static let appAccent = Color(red: 0xDD / 255.0, green: 0x55 / 255.0, blue: 0x19 / 255.0)
}

extension ShapeStyle where Self == Color {
    /// Allows the dot-shorthand `.appAccent` inside `.fill`, `.foregroundStyle`,
    /// `.background`, etc.
    static var appAccent: Color { Color.appAccent }
}

extension UIColor {
    static let appAccent = UIColor(red: 0xDD / 255.0, green: 0x55 / 255.0, blue: 0x19 / 255.0, alpha: 1.0)
}

// MARK: - Root Navigation

enum AppScreen {
    case splash
    case instruction
    case scan
}

struct RootView: View {
    @State private var screen: AppScreen = .splash
    @StateObject private var reportStore = ReportStore()
    @State private var showReports = false
    /// Shared namespace so the company logo + LENSRULER+ wordmark can morph
    /// between splash and instruction with `matchedGeometryEffect`.
    @Namespace private var brandNS

    var body: some View {
        ZStack {
            switch screen {
            case .splash:
                SplashView(brandNS: brandNS) {
                    // Slow-ish spring so the logo glides into top-left.
                    withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) {
                        screen = .instruction
                    }
                }

            case .instruction:
                InstructionView(
                    brandNS: brandNS,
                    reportCount: reportStore.reports.count,
                    onStart: {
                        withAnimation(.easeInOut(duration: 0.4)) {
                            screen = .scan
                        }
                    },
                    onReports: { showReports = true }
                )

            case .scan:
                ScanView(
                    reportStore: reportStore,
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.4)) {
                            screen = .instruction
                        }
                    },
                    onReports: { showReports = true }
                )
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showReports) {
            ReportsView(store: reportStore)
        }
    }
}

// MARK: - Splash Screen

struct SplashView: View {
    let brandNS: Namespace.ID
    let onFinish: () -> Void

    var body: some View {
        ZStack {
            // Same orange gradient + pinstripes as the landing page so the
            // background doesn't visually change during the transition; only
            // foreground elements animate in.
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0xED / 255.0, green: 0x8D / 255.0, blue: 0x55 / 255.0), location: 0.0),
                    .init(color: Color.appAccent,                                                    location: 0.5),
                    .init(color: Color(red: 0xED / 255.0, green: 0x8D / 255.0, blue: 0x55 / 255.0), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VerticalLinesPattern().ignoresSafeArea()

            // Centered company logo — large; it will fly to the top-left
            // corner of InstructionView via matchedGeometryEffect.
            VStack(spacing: 28) {
                if let logo = UIImage(named: "logo") {
                    Image(uiImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 130)
                        .matchedGeometryEffect(id: "companyLogo", in: brandNS)
                } else {
                    Text("STOPTOOPTICS")
                        .font(.system(size: 32, weight: .light)).tracking(6)
                        .foregroundStyle(.white)
                        .matchedGeometryEffect(id: "companyLogo", in: brandNS)
                }
            }

            // App-logo wordmark anchored at bottom (same position as landing
            // → no animation needed, just stays put).
            VStack {
                Spacer()
                Image("app-logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .frame(height: 36)
                    .matchedGeometryEffect(id: "appLogo", in: brandNS)
                    .padding(.bottom, 24)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                onFinish()
            }
        }
    }
}

// MARK: - Instruction Screen

struct InstructionView: View {
    let brandNS: Namespace.ID
    let reportCount: Int
    let onStart: () -> Void
    let onReports: () -> Void

    /// Toggled true after the matched-geometry transition finishes so the
    /// rest of the UI fades in (instead of all popping in immediately).
    @State private var contentVisible = false

    var body: some View {
        ZStack {
            // Diagonal 3-stop gradient — lighter at the top-left and
            // bottom-right corners, deepest along the middle of the diagonal.
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0xED / 255.0, green: 0x8D / 255.0, blue: 0x55 / 255.0), location: 0.0),
                    .init(color: Color.appAccent,                                                    location: 0.5),
                    .init(color: Color(red: 0xED / 255.0, green: 0x8D / 255.0, blue: 0x55 / 255.0), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // Vertical line texture — fine pinstripes with varying opacity
            // for a tactile, branded feel.
            VerticalLinesPattern()
                .ignoresSafeArea()

            // Top bar: company logo (left, animated in from splash) +
            // reports button (right, fades in)
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    if let logo = UIImage(named: "logo") {
                        Image(uiImage: logo)
                            .resizable()
                            .scaledToFit()
                            .frame(height: 64)
                            .matchedGeometryEffect(id: "companyLogo", in: brandNS)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("STOPTOOPTICS")
                                .font(.system(size: 18, weight: .light))
                                .tracking(4)
                            Text("圣谱光学")
                                .font(.system(size: 16, weight: .light))
                                .tracking(8)
                        }
                        .foregroundStyle(.white)
                        .matchedGeometryEffect(id: "companyLogo", in: brandNS)
                    }

                    Spacer()

                    Button(action: onReports) {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 16, weight: .medium))
                            Text("报告")
                                .font(.system(size: 15, weight: .medium))
                            if reportCount > 0 {
                                Text("\(reportCount)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.appAccent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.white, in: Capsule())
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background {
                            Capsule()
                                .fill(.white.opacity(0.18))
                                .overlay {
                                    Capsule().stroke(.white.opacity(0.45), lineWidth: 1)
                                }
                        }
                    }
                    .opacity(contentVisible ? 1 : 0)
                }
                .padding(.horizontal, 36)
                .padding(.top, 28)

                Spacer()

                // Bottom: app-logo wordmark (matched element, slides up from
                // splash bottom) + version (right, fades in)
                ZStack {
                    Image("app-logo")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white)
                        .frame(height: 36)
                        .matchedGeometryEffect(id: "appLogo", in: brandNS)

                    HStack {
                        Spacer()
                        Text("v\(appVersion)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                            .tracking(1)
                            .padding(.trailing, 36)
                            .opacity(contentVisible ? 1 : 0)
                    }
                }
                .padding(.bottom, 24)
            }

            // Centered content: 3 step cards + start button
            VStack(spacing: 28) {
                HStack(alignment: .top, spacing: 20) {
                    stepCard(number: "1",
                             title: "佩戴眼镜",
                             subtitle: "请被测者正对设备并佩戴待测镜架")
                    stepCard(number: "2",
                             title: "对准面部",
                             subtitle: "将摄像头水平对准被测者双眼区域")
                    stepCard(number: "3",
                             title: "保持稳定",
                             subtitle: "稳定 4 秒以完成自动测量与记录")
                }

                Button(action: onStart) {
                    Text("开始扫描")
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(4)
                        .foregroundStyle(.appAccent)
                        .padding(.horizontal, 64)
                        .padding(.vertical, 17)
                        .background {
                            Capsule()
                                .fill(.white)
                                .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 8)
                        }
                }
                .buttonStyle(PressEffectStyle())
                .padding(.top, 12)
            }
            .padding(.horizontal, 40)
            .offset(y: 30)
            .opacity(contentVisible ? 1 : 0)
        }
        .onAppear {
            // Wait for the matched logo to settle, then fade everything else in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                withAnimation(.easeIn(duration: 0.45)) {
                    contentVisible = true
                }
            }
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private func stepCard(number: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(number)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background {
                        Circle()
                            .stroke(.white.opacity(0.7), lineWidth: 1)
                    }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.78))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 200, alignment: .leading)
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.10))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.30), lineWidth: 0.5)
                }
        }
    }
}

/// Decorative full-screen pinstripe pattern in white — uses a deterministic
/// pseudo-random opacity per line so the texture looks natural without being
/// noisy.
private struct VerticalLinesPattern: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 4.5
            var x: CGFloat = 0
            var i = 0
            while x <= size.width {
                // Hash-like opacity: deterministic, varied between [0.05, 0.22]
                let h = sin(Double(i) * 12.9898) * 43758.5453
                let frac = abs(h - h.rounded(.down))
                let opacity = 0.05 + frac * 0.17
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(.white.opacity(opacity)), lineWidth: 0.5)
                x += spacing
                i += 1
            }
        }
    }
}

struct PressEffectStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Scan Screen

struct ScanView: View {
    @ObservedObject var reportStore: ReportStore
    let onBack: () -> Void
    let onReports: () -> Void

    @State private var frameMeasurements: FrameMeasurements?
    @State private var isDetecting: Bool = false
    @State private var faceAlignment: FaceAlignmentState = .noFace
    @State private var rearStabilityProgress: Double = 0
    @State private var lockedMeasurements: FrameMeasurements?
    @State private var lockedScanData: LockedScanData?
    @State private var showGoToReports = false

    var body: some View {
        ZStack {
            RearCameraView(
                measurements: $frameMeasurements,
                isDetecting: $isDetecting,
                faceAlignment: $faceAlignment,
                rearStabilityProgress: $rearStabilityProgress,
                lockedMeasurements: $lockedMeasurements,
                onLock: { data in lockedScanData = data }
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if lockedMeasurements == nil {
                    alignmentGuideOverlay
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: isDetecting)
        .animation(.easeInOut(duration: 0.3), value: faceAlignment)
        .animation(.easeInOut(duration: 0.3), value: lockedMeasurements != nil)
        .fullScreenCover(item: Binding(get: { lockedScanData }, set: { lockedScanData = $0 })) { data in
            ScanReviewView(
                data: data,
                onSave: { finalMeasurements, snapshot in
                    saveReport(measurements: finalMeasurements, snapshot: snapshot)
                    lockedScanData = nil
                    showGoToReports = true
                },
                onDiscard: {
                    lockedScanData = nil
                    resetScanState()
                }
            )
        }
        .alert("报告已保存", isPresented: $showGoToReports) {
            Button("继续测量", role: .cancel) {
                resetScanState()
            }
            Button("查看报告") {
                resetScanState()
                onReports()
            }
        } message: {
            Text("是否立即查看该报告？")
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            Button(action: onBack) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                    Text("返回")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay { Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5) }
                }
            }

            Spacer()

            Button(action: onReports) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                    Text("报告")
                        .font(.system(size: 15, weight: .medium))
                    if !reportStore.reports.isEmpty {
                        Text("\(reportStore.reports.count)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.appAccent, in: Capsule())
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay { Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5) }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
    }

    // MARK: - Alignment Guide

    private var alignmentGuideOverlay: some View {
        VStack(spacing: 16) {
            switch faceAlignment {
            case .noFace:
                Image(systemName: "face.dashed")
                    .font(.system(size: 48))
                    .foregroundStyle(.white.opacity(0.4))
                Text("请将面部置于画面中")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))

            case .yawLeft:
                Image(systemName: "arrow.left")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(.yellow)
                Text("请向左转头")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.yellow)

            case .yawRight:
                Image(systemName: "arrow.right")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(.yellow)
                Text("请向右转头")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.yellow)

            case .rollLeft:
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.yellow)
                Text("请向右倾斜头部")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.yellow)

            case .rollRight:
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.yellow)
                Text("请向左倾斜头部")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.yellow)

            case .pitchUp:
                Image(systemName: "arrow.down")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(.yellow)
                Text("请稍微低头")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.yellow)

            case .pitchDown:
                Image(systemName: "arrow.up")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(.yellow)
                Text("请稍微抬头")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.yellow)

            case .aligned:
                if rearStabilityProgress < 0 {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 48))
                        .foregroundStyle(.appAccent)
                        .symbolEffect(.pulse)
                    Text("正在稳定…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.appAccent)
                    Text("请保持姿势不动")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                } else if rearStabilityProgress < 1.0 {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 48))
                        .foregroundStyle(.green)
                    Text("正在测量…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.green)

                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.15), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: rearStabilityProgress)
                            .stroke(.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 50, height: 50)
                }
            }
        }
        .padding(24)
        .transition(.opacity)
    }

    // MARK: - Save

    private func saveReport(measurements: FrameMeasurements, snapshot: UIImage) {
        let id = UUID().uuidString
        let fileName = "\(id).jpg"
        ReportStore.saveImage(snapshot, fileName: fileName)
        let report = MeasurementReport(
            id: id,
            date: Date(),
            measurements: measurements,
            imageFileName: fileName
        )
        reportStore.save(report)
    }

    private func resetScanState() {
        withAnimation(.easeInOut(duration: 0.3)) {
            lockedMeasurements = nil
            rearStabilityProgress = 0
        }
    }
}

// MARK: - Scan Review (post-lock manual edit)

/// Post-lock review screen. Shows the captured snapshot with two draggable
/// bboxes; recomputes measurements live from depth + intrinsics retained from
/// the lock frame. The user can pan or resize each box and then save.
enum ReviewSlot: Equatable, Hashable { case left, right }

/// One bbox + its drag/resize handles. Lives as its own view struct so
/// SwiftUI tracks per-bbox state cleanly and re-renders position/size when
/// the binding changes during a drag.
struct EditableBBoxView: View {
    @Binding var bbox: CGRect
    let isEditing: Bool
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat
    let imageSize: CGSize
    /// Customer-perspective label ("L" or "R"). Rendered as a tag at one of
    /// the bbox's top corners.
    var label: String = ""
    /// Which top corner the label sits OUTSIDE of.
    var labelCorner: TagCorner = .topLeft
    /// Reports the active touch's screen-space position so the parent can
    /// auto-hide the bottom measurement panel when the user is dragging in
    /// that zone. nil = no active touch.
    var onTouchPosition: ((CGPoint?) -> Void)? = nil

    @State private var dragOrigin: CGRect?

    enum Corner { case topLeft, topRight, bottomLeft, bottomRight }
    enum TagCorner { case topLeft, topRight }

    var body: some View {
        let viewRect = CGRect(
            x: originX + bbox.minX * scale,
            y: originY + bbox.minY * scale,
            width: bbox.width  * scale,
            height: bbox.height * scale
        )
        let strokeColor: Color = isEditing ? .appAccent : .white.opacity(0.55)
        let fillOp: Double     = isEditing ? 0.12 : 0.04
        let strokeWidth: CGFloat = isEditing ? 2.5 : 1.5

        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(strokeColor.opacity(fillOp))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(strokeColor, lineWidth: strokeWidth)
                }
                .frame(width: viewRect.width, height: viewRect.height)
                .position(x: viewRect.midX, y: viewRect.midY)
                .allowsHitTesting(isEditing)
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if dragOrigin == nil { dragOrigin = bbox }
                            guard let origin = dragOrigin else { return }
                            var r = origin
                            r.origin.x += value.translation.width  / scale
                            r.origin.y += value.translation.height / scale
                            bbox = clamped(r)
                            onTouchPosition?(value.location)
                        }
                        .onEnded { _ in
                            dragOrigin = nil
                            onTouchPosition?(nil)
                        }
                )

            if isEditing {
                cornerHandle(at: CGPoint(x: viewRect.minX, y: viewRect.minY), edge: .topLeft)
                cornerHandle(at: CGPoint(x: viewRect.maxX, y: viewRect.minY), edge: .topRight)
                cornerHandle(at: CGPoint(x: viewRect.minX, y: viewRect.maxY), edge: .bottomLeft)
                cornerHandle(at: CGPoint(x: viewRect.maxX, y: viewRect.maxY), edge: .bottomRight)
            }

            // L / R tag — sits OUTSIDE the bbox at one of the top corners.
            if !label.isEmpty {
                let tagX: CGFloat = (labelCorner == .topLeft) ? viewRect.minX : viewRect.maxX
                Text(label)
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.appAccent)
                            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
                    }
                    .position(x: tagX, y: viewRect.minY - 14)
            }
        }
    }

    private func cornerHandle(at pt: CGPoint, edge: Corner) -> some View {
        Circle()
            .fill(Color.appAccent)
            .overlay { Circle().stroke(.white, lineWidth: 2) }
            .frame(width: 28, height: 28)
            .shadow(color: .black.opacity(0.4), radius: 4, x: 0, y: 2)
            .position(pt)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        if dragOrigin == nil { dragOrigin = bbox }
                        guard let origin = dragOrigin else { return }
                        let dx = value.translation.width  / scale
                        let dy = value.translation.height / scale
                        var r = origin
                        switch edge {
                        case .topLeft:
                            r.origin.x += dx; r.size.width  -= dx
                            r.origin.y += dy; r.size.height -= dy
                        case .topRight:
                            r.size.width  += dx
                            r.origin.y    += dy; r.size.height -= dy
                        case .bottomLeft:
                            r.origin.x += dx; r.size.width  -= dx
                            r.size.height += dy
                        case .bottomRight:
                            r.size.width  += dx
                            r.size.height += dy
                        }
                        if r.size.width < 20 || r.size.height < 15 { return }
                        bbox = clamped(r)
                        onTouchPosition?(value.location)
                    }
                    .onEnded { _ in
                        dragOrigin = nil
                        onTouchPosition?(nil)
                    }
            )
    }

    private func clamped(_ r: CGRect) -> CGRect {
        var c = r
        c.origin.x = max(0, min(c.origin.x, imageSize.width  - c.size.width))
        c.origin.y = max(0, min(c.origin.y, imageSize.height - c.size.height))
        return c
    }
}

struct ScanReviewView: View {
    let data: LockedScanData
    let onSave: (FrameMeasurements, UIImage) -> Void
    let onDiscard: () -> Void

    @State private var leftBBox: CGRect
    @State private var rightBBox: CGRect
    @State private var measurements: FrameMeasurements
    /// nil = view-only (both bboxes shown, no editing). .left / .right = only
    /// that bbox shown and editable.
    @State private var editingSlot: ReviewSlot? = nil
    /// Frozen bbox snapshot at slot-change time; defines the zoom transform so
    /// the camera doesn't follow the bbox around as the user drags it.
    @State private var zoomAnchorBBox: CGRect?
    /// Y of the currently-active touch (in screen coords). Drives the
    /// auto-hide of the bottom measurement panel.
    @State private var activeTouchY: CGFloat?

    init(data: LockedScanData,
         onSave: @escaping (FrameMeasurements, UIImage) -> Void,
         onDiscard: @escaping () -> Void) {
        self.data = data
        self.onSave = onSave
        self.onDiscard = onDiscard
        _leftBBox  = State(initialValue: data.leftBBox)
        _rightBBox = State(initialValue: data.rightBBox)
        _measurements = State(initialValue: data.initial)
    }

    var body: some View {
        GeometryReader { geo in
            // Image is in camera-pixel coords (data.imageSize). Bboxes are too,
            // so they share a single (originX, originY, scale) transform.
            let imgSize = data.imageSize
            let transform = computeTransform(geo: geo.size, imgSize: imgSize)
            let scale = transform.scale
            let originX = transform.originX
            let originY = transform.originY
            let imgW = imgSize.width  * scale
            let imgH = imgSize.height * scale

            ZStack {
                Color.black.ignoresSafeArea()

                // Zoomable layer (image + bboxes share the transform)
                ZStack {
                    Image(uiImage: data.snapshot)
                        .resizable()
                        .frame(width: imgW, height: imgH)
                        .position(x: originX + imgW / 2, y: originY + imgH / 2)

                    // Customer's LEFT lens — sits on image-right side of the
                    // backdrop, so its outer-top corner is top-right.
                    EditableBBoxView(
                        bbox: $leftBBox,
                        isEditing: editingSlot == .left,
                        originX: originX, originY: originY, scale: scale,
                        imageSize: imgSize,
                        label: "L",
                        labelCorner: .topRight,
                        onTouchPosition: { activeTouchY = $0?.y }
                    )
                    .opacity(editingSlot == .right ? 0 : 1)
                    .allowsHitTesting(editingSlot != .right)

                    // Customer's RIGHT lens — image-left side, tag at top-left.
                    EditableBBoxView(
                        bbox: $rightBBox,
                        isEditing: editingSlot == .right,
                        originX: originX, originY: originY, scale: scale,
                        imageSize: imgSize,
                        label: "R",
                        labelCorner: .topLeft,
                        onTouchPosition: { activeTouchY = $0?.y }
                    )
                    .opacity(editingSlot == .left ? 0 : 1)
                    .allowsHitTesting(editingSlot != .left)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()

                // UI overlay: never clipped, always on top
                VStack {
                    HStack {
                        Button(action: onDiscard) {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                                Text("丢弃")
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background {
                                Capsule().fill(.ultraThinMaterial)
                                    .overlay { Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5) }
                            }
                        }
                        Spacer()
                        slotPicker
                        Spacer()
                        Button {
                            onSave(measurements, composedSnapshot())
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                                Text("保存")
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background {
                                Capsule().fill(Color.appAccent)
                                    .shadow(color: .appAccent.opacity(0.5), radius: 12, x: 0, y: 4)
                            }
                        }
                    }
                    .padding(.horizontal, 24).padding(.top, 16)

                    Spacer()

                    // Panel: pass-through clicks (so corner handles dragged
                    // into this area still work), and slides off-screen when
                    // a touch is active in its zone.
                    let panelHideY: CGFloat = 200
                    let panelZoneTop = geo.size.height - 140
                    let hidePanel = (activeTouchY ?? 0) > panelZoneTop
                    measurementPanel
                        .padding(.horizontal, 24).padding(.bottom, 20)
                        .allowsHitTesting(false)
                        .offset(y: hidePanel ? panelHideY : 0)
                        .opacity(hidePanel ? 0 : 1)
                        .animation(.easeInOut(duration: 0.18), value: hidePanel)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: leftBBox)  { _, _ in recompute() }
        .onChange(of: rightBBox) { _, _ in recompute() }
    }

    /// Transform from image-pixel coords to viewport coords. When `editingSlot`
    /// is set, we zoom on the anchor bbox so the user can fine-tune at ~200%
    /// of fit-all. The anchor is captured at slot change so the camera stays
    /// put while the user drags the bbox around.
    private func computeTransform(geo: CGSize, imgSize: CGSize)
        -> (scale: CGFloat, originX: CGFloat, originY: CGFloat)
    {
        if editingSlot != nil, let bbox = zoomAnchorBBox {
            // Zoom so the bbox's larger dimension occupies ~55% of the
            // shorter viewport dim → roughly 200% of fit-all, with breathing
            // room around the bbox so the user can drag corners outward.
            let targetFraction: CGFloat = 0.55
            let z = min(
                geo.width  * targetFraction / max(bbox.width, 1),
                geo.height * targetFraction / max(bbox.height, 1)
            )
            let oX = geo.width  / 2 - bbox.midX * z
            let oY = geo.height / 2 - bbox.midY * z
            return (z, oX, oY)
        } else {
            // Fit-all (browse mode)
            let s = min(geo.width / imgSize.width, geo.height / imgSize.height)
            let oX = (geo.width  - imgSize.width  * s) / 2
            let oY = (geo.height - imgSize.height * s) / 2
            return (s, oX, oY)
        }
    }

    // MARK: - Three-segment picker

    private var slotPicker: some View {
        HStack(spacing: 4) {
            segmentButton(title: "左镜片", isOn: editingSlot == .left)  { selectSlot(.left) }
            segmentButton(title: "浏览",   isOn: editingSlot == nil)    { selectSlot(nil) }
            segmentButton(title: "右镜片", isOn: editingSlot == .right) { selectSlot(.right) }
        }
        .padding(4)
        .background {
            Capsule().fill(.ultraThinMaterial)
                .overlay { Capsule().stroke(.white.opacity(0.12), lineWidth: 0.5) }
        }
    }

    /// Update editing slot + zoom anchor in a single animated state batch so
    /// the zoom transition is one smooth step.
    private func selectSlot(_ slot: ReviewSlot?) {
        withAnimation(.easeInOut(duration: 0.28)) {
            switch slot {
            case .left:  zoomAnchorBBox = leftBBox
            case .right: zoomAnchorBBox = rightBBox
            case .none:  zoomAnchorBBox = nil
            }
            editingSlot = slot
        }
    }

    private func segmentButton(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? Color.white : Color.white.opacity(0.6))
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background {
                    if isOn {
                        Capsule().fill(Color.appAccent)
                            .shadow(color: .appAccent.opacity(0.45), radius: 6, x: 0, y: 2)
                    }
                }
        }
    }

    // MARK: - Recompute + display

    private func recompute() {
        measurements = recomputeMeasurements(from: data,
                                             leftBBox: leftBBox,
                                             rightBBox: rightBBox)
    }

    private var measurementPanel: some View {
        let unit = measurements.isCalibrated ? "mm" : "px"
        let pd  = String(format: "%.1f", measurements.pupillaryDistance)
        let lh  = String(format: "%.1f", measurements.leftEye?.hBox ?? 0)
        let lv  = String(format: "%.1f", measurements.leftEye?.vBox ?? 0)
        let rh  = String(format: "%.1f", measurements.rightEye?.hBox ?? 0)
        let rv  = String(format: "%.1f", measurements.rightEye?.vBox ?? 0)
        let dbl = String(format: "%.1f", measurements.dbl)

        return HStack(spacing: 18) {
            metric("PD",   pd,  unit)
            metric("L hBox", lh, unit)
            metric("L vBox", lv, unit)
            metric("R hBox", rh, unit)
            metric("R vBox", rv, unit)
            metric("DBL",  dbl, unit)
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.12), lineWidth: 0.5) }
        }
    }

    private func metric(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .tracking(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 20, weight: .light, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text(unit)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    /// Compose a snapshot that includes the (possibly user-adjusted) bbox
    /// overlays + L/R tags so the saved report image reflects what the user
    /// confirmed. Snapshot is the clean camera image, so coords map 1:1.
    private func composedSnapshot() -> UIImage {
        let baseSize = data.snapshot.size
        let renderer = UIGraphicsImageRenderer(size: baseSize)
        return renderer.image { ctx in
            data.snapshot.draw(in: CGRect(origin: .zero, size: baseSize))

            // Image is camera-space, bboxes are camera-space → map directly.
            let cg = ctx.cgContext
            let tagFont = UIFont.systemFont(ofSize: 28, weight: .heavy)
            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: tagFont,
                .foregroundColor: UIColor.white
            ]

            func drawBox(_ r: CGRect, label: String, atCorner corner: EditableBBoxView.TagCorner) {
                cg.setStrokeColor(UIColor.appAccent.cgColor)
                cg.setLineWidth(4)
                UIBezierPath(roundedRect: r, cornerRadius: 8).stroke()

                let tagSize = (label as NSString).size(withAttributes: tagAttrs)
                let pad: CGFloat = 8
                let tagW = tagSize.width  + pad * 2
                let tagH = tagSize.height + pad
                let tagX: CGFloat = (corner == .topLeft) ? r.minX - tagW / 2 : r.maxX - tagW / 2
                let tagY = r.minY - tagH - 6
                let tagRect = CGRect(x: tagX, y: tagY, width: tagW, height: tagH)
                UIColor.appAccent.setFill()
                UIBezierPath(roundedRect: tagRect, cornerRadius: 8).fill()
                (label as NSString).draw(
                    at: CGPoint(x: tagRect.minX + pad, y: tagRect.minY + pad / 2 - 2),
                    withAttributes: tagAttrs
                )
            }

            drawBox(leftBBox,  label: "L", atCorner: .topRight)
            drawBox(rightBBox, label: "R", atCorner: .topLeft)
        }
    }
}
