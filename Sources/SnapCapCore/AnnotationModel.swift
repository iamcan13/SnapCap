import AppKit
import CoreImage

/// 편집기 도구
public enum EditorTool: String, CaseIterable {
    case select
    case arrow
    case line
    case rect
    case ellipse
    case text
    case bubble
    case brush
    case marker
    case blurPixel
    case blurGaussian
    case blurSolid
    case number

    public var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .bubble: return "bubble.left"
        case .brush: return "paintbrush.pointed"
        case .marker: return "highlighter"
        case .blurPixel: return "checkerboard.rectangle"
        case .blurGaussian: return "drop.fill"
        case .blurSolid: return "square.fill"
        case .number: return "1.circle"
        }
    }

    public var label: String {
        switch self {
        case .select: return "선택"
        case .arrow: return "화살표"
        case .line: return "선"
        case .rect: return "사각형"
        case .ellipse: return "타원"
        case .text: return "텍스트"
        case .bubble: return "말풍선"
        case .brush: return "붓"
        case .marker: return "마커"
        case .blurPixel: return "모자이크"
        case .blurGaussian: return "블러"
        case .blurSolid: return "가림"
        case .number: return "번호"
        }
    }

    public var isBlur: Bool {
        switch self {
        case .blurPixel, .blurGaussian, .blurSolid: return true
        default: return false
        }
    }

    /// UI에 노출되는 도구 — 모자이크(blurPixel)는 뺐다: "블러는 진짜 부드러운 블러 하나"가 방침
    public static var uiTools: [EditorTool] {
        allCases.filter { $0 != .blurPixel }
    }

    /// 슬라이더 라벨 (도구별로 의미가 다름)
    public var sliderLabel: String {
        if self == .blurPixel { return "셀 크기" }
        if self == .blurGaussian { return "블러 반경" }
        switch self {
        case .text, .bubble, .number: return "글자 크기"
        default: return "선 굵기"
        }
    }
}

/// 블러 계열 슬라이더 공통 범위 — 설정창과 편집기 팔레트가 같은 상수를 쓰게 통일.
/// (설정 저장값이 팔레트 슬라이더 범위 밖에 놓이는 불일치 방지)
public enum IntensityRange {
    /// 가우시안 블러 반경
    public static let blur = 4.0...80.0
    /// 모자이크 셀 크기
    public static let cell = 3.0...60.0
}

/// 편집 상태 (undo 단위 스냅샷)
public struct EditorState {
    public var annotations: [Annotation]
    public var numberCounter: Int

    public init(annotations: [Annotation] = [], numberCounter: Int = 0) {
        self.annotations = annotations
        self.numberCounter = numberCounter
    }
}

/// 이동/꼬리 드래그의 undo — 드래그 전 스냅샷과 비교해 변화가 있을 때만 push하기 위해 필요
extension EditorState: Equatable {}

/// 캡처 이미지 위에 얹히는 주석 하나.
/// 좌표는 논리 단위(이미지 픽셀 ÷ pixelScale)이고, 원점은 좌상단.
/// points: 도형류 [시작, 끝], 말풍선 [좌상단, 우하단, 꼬리끝], 텍스트 [원점, 우하단], 붓/마커 [점들…], 번호 [중심]
public struct Annotation {
    public var id = UUID()
    public var kind: EditorTool
    public var points: [CGPoint]
    public var color: NSColor
    public var strokeWidth: CGFloat
    public var text: String?
    public var fontSize: CGFloat = 18
    /// 블러 반경 / 모자이크 셀 크기
    public var intensity: Int = 14
    public var number: Int = 0
    /// 손그림 흔들림용 결정적 시드 (매 렌더 동일한 모양 유지)
    public var seed: UInt64 = 0

    public init(kind: EditorTool, points: [CGPoint], color: NSColor,
                strokeWidth: CGFloat, text: String? = nil,
                fontSize: CGFloat = 18, intensity: Int = 14, number: Int = 0) {
        self.kind = kind
        self.points = points
        self.color = color
        self.strokeWidth = strokeWidth
        self.text = text
        self.fontSize = fontSize
        self.intensity = intensity
        self.number = number
        let u = UUID()
        // UUID 바이트 → 시드
        let mir = u.uuid
        let lo = UInt64(mir.0) | UInt64(mir.1) << 8 | UInt64(mir.2) << 16 | UInt64(mir.3) << 24
            | UInt64(mir.4) << 32 | UInt64(mir.5) << 40 | UInt64(mir.6) << 48 | UInt64(mir.7) << 56
        let hi = UInt64(mir.8) | UInt64(mir.9) << 8 | UInt64(mir.10) << 16 | UInt64(mir.11) << 24
            | UInt64(mir.12) << 32 | UInt64(mir.13) << 40 | UInt64(mir.14) << 48 | UInt64(mir.15) << 56
        let s = lo ^ (hi &* 0x9E3779B97F4A7C15)
        self.seed = s == 0 ? 0x1234567 : s
    }

    /// points[0], points[1]로 만든 정규화 사각형 (좌상단 원점 좌표)
    public var rect: CGRect {
        guard points.count >= 2 else {
            return CGRect(x: points.first?.x ?? 0, y: points.first?.y ?? 0, width: 0, height: 0)
        }
        return CGRect(x: min(points[0].x, points[1].x),
                      y: min(points[0].y, points[1].y),
                      width: abs(points[1].x - points[0].x),
                      height: abs(points[1].y - points[0].y))
    }

    /// 말풍선 꼬리 끝점 (명시되지 않으면 하단 기본 위치)
    public var tailPoint: CGPoint {
        if points.count >= 3 { return points[2] }
        let r = rect
        return CGPoint(x: r.minX + r.width * 0.35, y: r.maxY + 22)
    }

    public mutating func setTail(_ p: CGPoint) {
        if points.count < 3 { points.append(tailPoint) }
        points[2] = p
    }

    public var bounds: CGRect {
        let m = strokeWidth / 2 + 6
        switch kind {
        case .rect, .ellipse, .bubble, .blurPixel, .blurGaussian, .blurSolid:
            var b = rect.insetBy(dx: -m, dy: -m)
            if kind == .bubble { b = b.union(CGRect(origin: tailPoint, size: .zero)) }
            return b
        case .arrow, .line:
            guard points.count >= 2 else { return rect }
            return rect.insetBy(dx: -m, dy: -m)
        case .brush, .marker:
            var b = CGRect.zero
            for p in points { b = b.isEmpty ? CGRect(origin: p, size: .zero) : b.union(CGRect(origin: p, size: .zero)) }
            let w = kind == .marker ? strokeWidth * 5 : strokeWidth
            return b.insetBy(dx: -w / 2 - 4, dy: -w / 2 - 4)
        case .text:
            return rect
        case .number:
            let r = numberRadius
            let c = points.first ?? .zero
            return CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        case .select:
            return .zero
        }
    }

    public var numberRadius: CGFloat { max(14, fontSize * 0.8) }

    public mutating func translate(by d: CGPoint) {
        for i in points.indices { points[i].x += d.x; points[i].y += d.y }
    }

    public func hitTest(_ p: CGPoint) -> Bool {
        bounds.insetBy(dx: -4, dy: -4).contains(p)
    }

    /// 말풍선 꼬리 끝 근처인지 (편집 핸들)
    public func hitTestTail(_ p: CGPoint, radius: CGFloat = 10) -> Bool {
        kind == .bubble && hypot(p.x - tailPoint.x, p.y - tailPoint.y) <= radius
    }
}

/// 멤버 전부 Equatable — 신설 합성 (이동/꼬리 드래그 undo의 상태 비교용)
extension Annotation: Equatable {}

// MARK: - 손그림(스케치) 흔들기

/// 결정적 의사난수 — 같은 시드면 같은 흔들림
struct Wobble {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
    }
    mutating func offset(_ amplitude: CGFloat) -> CGFloat {
        CGFloat(next() - 0.5) * 2 * amplitude
    }
}

enum SketchStyle {

    static func amplitude(for a: Annotation) -> CGFloat {
        let size = max(max(a.rect.width, a.rect.height), 40)
        return min(3.2, max(1.0, size * 0.008))
    }

    /// 손으로 그린 직선
    static func line(from p0: CGPoint, to p1: CGPoint, seed: UInt64, amplitude: CGFloat) -> CGPath {
        var w = Wobble(seed)
        let dist = max(1, hypot(p1.x - p0.x, p1.y - p0.y))
        let segs = max(4, Int(dist / 28))
        let dx = (p1.x - p0.x) / CGFloat(segs), dy = (p1.y - p0.y) / CGFloat(segs)
        // 수직 방향
        let nx = -(p1.y - p0.y) / dist, ny = (p1.x - p0.x) / dist
        let p = CGMutablePath()
        p.move(to: CGPoint(x: p0.x + nx * w.offset(amplitude), y: p0.y + ny * w.offset(amplitude)))
        for i in 1...segs {
            let jitter: CGFloat = i == segs ? 0 : w.offset(amplitude)
            p.addLine(to: CGPoint(x: p0.x + dx * CGFloat(i) + nx * jitter,
                                  y: p0.y + dy * CGFloat(i) + ny * jitter))
        }
        return p
    }

    /// 손으로 그린 사각형 — 코너가 살짝 넘어가는 스케치 느낌
    static func rect(_ r: CGRect, seed: UInt64, amplitude: CGFloat) -> CGPath {
        var w = Wobble(seed)
        let overshoot = min(5, amplitude * 2)
        let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY)
        let br = CGPoint(x: r.maxX, y: r.maxY), bl = CGPoint(x: r.minX, y: r.maxY)
        let p = CGMutablePath()
        // 좌상단에서 시작, 살짝 안쪽에서 시작해 코너를 넘어 그리기
        p.move(to: CGPoint(x: tl.x + w.offset(amplitude * 0.6), y: tl.y + w.offset(amplitude * 0.6)))
        // top edge → 우상단 약간 초과
        appendSketch(p, from: tr, to: CGPoint(x: tr.x + overshoot, y: tr.y - overshoot * 0.6),
                     segments: segCount(r.width), wobble: &w, amplitude: amplitude)
        // right edge → 우하단 초과
        appendSketch(p, from: br, to: CGPoint(x: br.x + overshoot * 0.6, y: br.y + overshoot),
                     segments: segCount(r.height), wobble: &w, amplitude: amplitude)
        // bottom edge → 좌하단 초과
        appendSketch(p, from: bl, to: CGPoint(x: bl.x - overshoot, y: bl.y + overshoot * 0.6),
                     segments: segCount(r.width), wobble: &w, amplitude: amplitude)
        // left edge → 시작점 근처로 복귀
        appendSketch(p, from: tl, to: CGPoint(x: tl.x - overshoot * 0.4, y: tl.y - overshoot * 0.4),
                     segments: segCount(r.height), wobble: &w, amplitude: amplitude)
        p.closeSubpath()
        return p
    }

    private static func segCount(_ len: CGFloat) -> Int {
        max(3, Int(len / 34))
    }

    private static func appendSketch(_ path: CGMutablePath, from a: CGPoint, to b: CGPoint,
                                     segments: Int, wobble: inout Wobble, amplitude: CGFloat) {
        let dist = max(1, hypot(b.x - a.x, b.y - a.y))
        let nx = -(b.y - a.y) / dist, ny = (b.x - a.x) / dist
        let dx = (b.x - a.x) / CGFloat(segments), dy = (b.y - a.y) / CGFloat(segments)
        for i in 1...segments {
            let jitter: CGFloat = i == segments ? 0 : wobble.offset(amplitude)
            path.addLine(to: CGPoint(x: a.x + dx * CGFloat(i) + nx * jitter,
                                     y: a.y + dy * CGFloat(i) + ny * jitter))
        }
    }

    /// 손으로 그린 타원
    static func ellipse(_ r: CGRect, seed: UInt64, amplitude: CGFloat) -> CGPath {
        var w = Wobble(seed)
        let cx = r.midX, cy = r.midY
        let rx = max(2, r.width / 2), ry = max(2, r.height / 2)
        let segs = 36
        let start = w.next() * 0.4   // 시작각 랜덤 (라디안)
        let p = CGMutablePath()
        for i in 0...segs {
            let t = start + CGFloat(i) / CGFloat(segs) * (.pi * 2 + 0.25)
            let wob = 1 + w.offset(amplitude * 2.2) / max(rx, ry)
            let x = cx + rx * wob * cos(t)
            let y = cy + ry * wob * sin(t)
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        return p
    }
}

// MARK: - 블러 처리

enum BlurProcessor {

    static let ciContext = CIContext()

    /// 블러 주석의 처리된 이미지를 만든다. 논리 rect를 픽셀로 변환해 배경 이미지에 적용.
    static func processedImage(base: CGImage, annotation: Annotation, pixelScale: CGFloat) -> CGImage? {
        guard annotation.kind.isBlur else { return nil }
        if annotation.kind == .blurSolid { return nil }   // 렌더러가 직접 채움

        let pxRect = CGRect(x: annotation.rect.minX * pixelScale,
                            y: annotation.rect.minY * pixelScale,
                            width: annotation.rect.width * pixelScale,
                            height: annotation.rect.height * pixelScale)
        let clamped = pxRect.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height)).integral
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }

        switch annotation.kind {
        case .blurPixel:
            return pixelate(base: base, rect: clamped, cell: Double(max(2, annotation.intensity * Int(pixelScale))))
        case .blurGaussian:
            // 부드러운 진짜 블러 — 두 패스 스무딩. 반경은 과하지 않게 0.75 배율.
            return gaussian(base: base, rect: clamped,
                            radius: Double(max(4, annotation.intensity * Int(pixelScale))) * 0.75)
        default:
            return nil
        }
    }

    private static func crop(_ img: CGImage, _ r: CGRect) -> CGImage? {
        let clamped = r.intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height)).integral
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }
        return img.cropping(to: clamped)
    }

    private static func pixelate(base: CGImage, rect: CGRect, cell: Double) -> CGImage? {
        guard let cropped = crop(base, rect) else { return nil }
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        let ci = CIImage(cgImage: cropped)
        let inExtent = ci.extent
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(cell, forKey: kCIInputScaleKey)
        // 블록 정렬을 크롭 중앙 기준으로 — 원본 콘텐츠와 어긋나 보이지 않게 (CIVector 필수, CGPoint는 크래시)
        filter.setValue(CIVector(cgPoint: CGPoint(x: inExtent.midX, y: inExtent.midY)), forKey: kCIInputCenterKey)
        guard let out = filter.outputImage else { return nil }
        return ciContext.createCGImage(out, from: inExtent)
    }

    private static func gaussian(base: CGImage, rect: CGRect, radius: Double) -> CGImage? {
        let margin = Int(radius * 3)
        let bigRect = rect.insetBy(dx: CGFloat(-margin), dy: CGFloat(-margin))
        let clampedBig = bigRect.intersection(
            CGRect(x: 0, y: 0, width: base.width, height: base.height)).integral
        guard let cropped = crop(base, clampedBig) else { return nil }
        let ci = CIImage(cgImage: cropped)
        let inExtent = ci.extent
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        var out = filter.outputImage
        // 두 번째 패스 — 더 부드러운 확산
        if let first = out, radius >= 10, let filter2 = CIFilter(name: "CIGaussianBlur") {
            filter2.setValue(first.clampedToExtent(), forKey: kCIInputImageKey)
            filter2.setValue(radius * 0.6, forKey: kCIInputRadiusKey)
            out = filter2.outputImage
        }
        guard let out, let cg = ciContext.createCGImage(out, from: inExtent) else { return nil }
        // 큰 크롭 안에서 원래 rect 부분만 남김 (top-down 좌표)
        let inner = CGRect(x: rect.minX - clampedBig.minX,
                           y: rect.minY - clampedBig.minY,
                           width: rect.width, height: rect.height)
        return cg.cropping(to: inner.integral)
    }
}

// MARK: - 렌더러

public enum AnnotationRenderer {

    /// 모든 주석을 그린다. ctx는 논리 좌표(top-down, 원점 좌상단)로 변환된 상태여야 한다.
    public static func drawAll(_ annotations: [Annotation], in ctx: CGContext,
                               base: CGImage?, pixelScale: CGFloat) {
        var cache: [UUID: CGImage] = [:]
        for a in annotations {
            draw(a, in: ctx, base: base, pixelScale: pixelScale, blurCache: &cache)
        }
    }

    public static func draw(_ a: Annotation, in ctx: CGContext,
                            base: CGImage?, pixelScale: CGFloat,
                            blurCache: inout [UUID: CGImage]) {
        let r = a.rect
        switch a.kind {
        case .arrow: drawArrow(a, ctx)
        case .line:
            let path = SketchStyle.line(from: a.points.first ?? .zero, to: a.points.last ?? .zero,
                                        seed: a.seed, amplitude: SketchStyle.amplitude(for: a))
            drawStrokePath(path, a, ctx, alpha: 1, blend: .normal)
        case .rect: strokeRect(r, a, ctx)
        case .ellipse: strokeEllipse(r, a, ctx)
        case .text: drawText(a, ctx)
        case .bubble: drawBubble(a, ctx)
        case .brush: drawStrokePath(freehandPath(a.points), a, ctx, alpha: 1, blend: .normal)
        case .marker: drawStrokePath(freehandPath(a.points), a, ctx, alpha: 0.35, blend: .multiply, width: a.strokeWidth * 5)
        case .blurPixel, .blurGaussian: drawBlurred(a, ctx, base: base, pixelScale: pixelScale, blurCache: &blurCache)
        case .blurSolid: drawSolid(a, ctx)
        case .number: drawNumber(a, ctx)
        case .select: break
        }
    }

    // MARK: 도형들

    private static func drawArrow(_ a: Annotation, _ ctx: CGContext) {
        guard a.points.count >= 2 else { return }
        let p0 = a.points[0], p1 = a.points[1]
        let color = a.color.cgColor
        // 큰 머리
        let headLen = max(a.strokeWidth * 5.5, 20)
        let dist = hypot(p1.x - p0.x, p1.y - p0.y)
        guard dist > headLen else { return }
        let angle = atan2(p1.y - p0.y, p1.x - p0.x)

        // 본체 (손그림 스트로크)
        let body = SketchStyle.line(from: p0, to: CGPoint(x: p1.x - cos(angle) * headLen * 0.72,
                                                          y: p1.y - sin(angle) * headLen * 0.72),
                                     seed: a.seed &+ 7, amplitude: SketchStyle.amplitude(for: a))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(a.strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(body)
        ctx.strokePath()

        // 머리 (채운 삼각형) — 살짝 열린 V 날개
        for side in [-1.0, 1.0] {
            let a2 = angle + side * 0.42
            let wing = CGPoint(x: p1.x - cos(a2) * headLen, y: p1.y - sin(a2) * headLen)
            if side == -1 { ctx.beginPath(); ctx.move(to: p1) }
            ctx.addLine(to: wing)
        }
        ctx.closePath()
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    private static func freehandPath(_ points: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        guard points.count >= 2 else {
            if let s = points.first { p.move(to: s); p.addLine(to: s) }
            return p
        }
        p.move(to: points[0])
        for i in 1..<points.count {
            p.addLine(to: points[i])
        }
        return p
    }

    private static func drawStrokePath(_ path: CGPath, _ a: Annotation, _ ctx: CGContext,
                                       alpha: CGFloat, blend: CGBlendMode, width: CGFloat? = nil) {
        ctx.saveGState()
        ctx.setStrokeColor(a.color.withAlphaComponent(alpha).cgColor)
        ctx.setLineWidth(width ?? a.strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setBlendMode(blend)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func strokeRect(_ r: CGRect, _ a: Annotation, _ ctx: CGContext) {
        guard r.width > 0.5, r.height > 0.5 else { return }
        let path = SketchStyle.rect(r, seed: a.seed, amplitude: SketchStyle.amplitude(for: a))
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(a.strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func strokeEllipse(_ r: CGRect, _ a: Annotation, _ ctx: CGContext) {
        guard r.width > 0.5, r.height > 0.5 else { return }
        let path = SketchStyle.ellipse(r, seed: a.seed, amplitude: SketchStyle.amplitude(for: a))
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(a.strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawSolid(_ a: Annotation, _ ctx: CGContext) {
        let r = a.rect
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(r)
    }

    // MARK: 텍스트

    /// CT 텍스트를 (x, y)에 그린다. y 반전이 섞인 컨텍스트에서도 글자가 똑바로 보이도록
    /// 로컬 언플립 후 그린다. `y`는 텍스트 상단(top) 기준.
    private static func drawCTLine(_ line: CTLine, topAt p: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = CGPoint(x: 0, y: 0)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func makeLine(_ text: String, font: NSFont, color: NSColor) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTForegroundColorAttributeName as NSAttributedString.Key: color.cgColor,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    private static func drawText(_ a: Annotation, _ ctx: CGContext) {
        guard let text = a.text, !text.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: a.fontSize, weight: .semibold)
        let lineHeight = a.fontSize * 1.3
        var y = a.points[0].y
        for line in text.components(separatedBy: "\n") {
            if !line.isEmpty {
                let ctLine = makeLine(line, font: font, color: a.color)
                drawCTLine(ctLine, topAt: CGPoint(x: a.points[0].x, y: y), in: ctx)
            }
            y += lineHeight
        }
    }

    // MARK: 말풍선

    private static func drawBubble(_ a: Annotation, _ ctx: CGContext) {
        let r = a.rect
        guard r.width > 6, r.height > 6 else { return }
        let path = bubblePath(rect: r, tail: a.tailPoint)

        ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(a.strokeWidth)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()

        // 텍스트 (중앙 정렬, 본체 영역)
        if let text = a.text, !text.isEmpty {
            let font = NSFont.systemFont(ofSize: a.fontSize, weight: .regular)
            let lineHeight = a.fontSize * 1.3
            let lines = text.components(separatedBy: "\n")
            let body = bubbleBodyRect(rect: r, tail: a.tailPoint)
            let totalH = lineHeight * CGFloat(lines.count)
            let innerTop = body.minY + (body.height - totalH) / 2
            for (i, line) in lines.enumerated() {
                guard !line.isEmpty else { continue }
                let ctLine = makeLine(line, font: font, color: NSColor.black)
                let width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                let x = body.midX - width / 2
                let y = innerTop + lineHeight * CGFloat(i)
                drawCTLine(ctLine, topAt: CGPoint(x: x, y: y), in: ctx)
            }
        }
    }

    /// 말풍선 본체(꼬리 제외) 영역 — 외곽선(bubblePath)이 진실의 원천.
    /// 위 꼬리일 때 본체를 아래로 밀던 이전 구현은 텍스트가 외곽선보다 20px 아래에
    /// 배치되어 좁은 말풍선에서 아래 경계를 벗어나므로, 항상 rect를 그대로 반환한다.
    private static func bubbleBodyRect(rect r: CGRect, tail: CGPoint) -> CGRect {
        r
    }

    /// 말풍선 패스 — 꼬리 끝점을 어디로 놓든 연결되도록
    private static func bubblePath(rect: CGRect, tail: CGPoint) -> CGPath {
        let cr: CGFloat = 10
        let p = CGMutablePath()
        let tailW: CGFloat = 24

        // 꼬리가 닿는 변 결정
        let tailOnBottom = tail.y > rect.maxY
        let tailOnTop = tail.y < rect.minY
        let tailX = min(max(tail.x, rect.minX + cr), rect.maxX - cr)
        let tl = tailX - tailW / 2, tr = tailX + tailW / 2

        func roundedCorner(to: CGPoint, control: CGPoint) {
            p.addQuadCurve(to: to, control: control)
        }

        if tailOnBottom {
            p.move(to: CGPoint(x: rect.minX + cr, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - cr, y: rect.minY))
            roundedCorner(to: CGPoint(x: rect.maxX, y: rect.minY + cr), control: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cr))
            roundedCorner(to: CGPoint(x: rect.maxX - cr, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: min(tr, rect.maxX - cr), y: rect.maxY))
            p.addLine(to: CGPoint(x: tailX, y: tail.y))
            p.addLine(to: CGPoint(x: max(tl, rect.minX + cr), y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + cr, y: rect.maxY))
            roundedCorner(to: CGPoint(x: rect.minX, y: rect.maxY - cr), control: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cr))
            roundedCorner(to: CGPoint(x: rect.minX + cr, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            p.closeSubpath()
        } else if tailOnTop {
            p.move(to: CGPoint(x: rect.minX + cr, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX - cr, y: rect.maxY))
            roundedCorner(to: CGPoint(x: rect.maxX, y: rect.maxY - cr), control: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cr))
            roundedCorner(to: CGPoint(x: rect.maxX - cr, y: rect.minY), control: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: min(tr, rect.maxX - cr), y: rect.minY))
            p.addLine(to: CGPoint(x: tailX, y: tail.y))
            p.addLine(to: CGPoint(x: max(tl, rect.minX + cr), y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + cr, y: rect.minY))
            roundedCorner(to: CGPoint(x: rect.minX, y: rect.minY + cr), control: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cr))
            roundedCorner(to: CGPoint(x: rect.minX + cr, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
        } else {
            // 꼬리가 본체 옆/안쪽 — 하단 기본 삼각형
            p.move(to: CGPoint(x: rect.minX + cr, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - cr, y: rect.minY))
            roundedCorner(to: CGPoint(x: rect.maxX, y: rect.minY + cr), control: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cr))
            roundedCorner(to: CGPoint(x: rect.maxX - cr, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: min(tailX + tailW / 2, rect.maxX - cr), y: rect.maxY))
            p.addLine(to: CGPoint(x: tailX, y: tail.y))
            p.addLine(to: CGPoint(x: max(tailX - tailW / 2, rect.minX + cr), y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + cr, y: rect.maxY))
            roundedCorner(to: CGPoint(x: rect.minX, y: rect.maxY - cr), control: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cr))
            roundedCorner(to: CGPoint(x: rect.minX + cr, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            p.closeSubpath()
        }
        return p
    }

    // MARK: 번호

    private static func drawNumber(_ a: Annotation, _ ctx: CGContext) {
        let c = a.points.first ?? .zero
        let r = a.numberRadius
        ctx.setFillColor(a.color.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        let font = NSFont.systemFont(ofSize: a.fontSize * 0.9, weight: .bold)
        let ctLine = makeLine(String(a.number), font: font, color: NSColor.white)
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        let glyphH = CTLineGetBoundsWithOptions(ctLine, .useGlyphPathBounds).height
        let lineHeight = a.fontSize * 1.3
        drawCTLine(ctLine, topAt: CGPoint(x: c.x - width / 2, y: c.y - lineHeight / 2 + (lineHeight - glyphH) / 2 - 2), in: ctx)
    }

    // MARK: 블러

    private static func drawBlurred(_ a: Annotation, _ ctx: CGContext,
                                    base: CGImage?, pixelScale: CGFloat,
                                    blurCache: inout [UUID: CGImage]) {
        let r = a.rect
        guard r.width > 1, r.height > 1 else { return }
        guard let base else { return }
        var img = blurCache[a.id]
        if img == nil {
            img = BlurProcessor.processedImage(base: base, annotation: a, pixelScale: pixelScale)
            if let img { blurCache[a.id] = img }
        }
        if let img {
            // processedImage는 이미지 경계에 막혀 잘린(clamped) 크롭 — 잘린 크기를 전체 r에
            // 늘려 그리지 않도록 가시 영역(vis)만 그린다. flipped CTM(top-down)에서 draw는
            // 상하 반전으로 그리므로 로컬 언플립으로 보정(배경 이미지와 동일 처리).
            let vis = r.intersection(CGRect(x: 0, y: 0,
                                            width: CGFloat(base.width) / pixelScale,
                                            height: CGFloat(base.height) / pixelScale))
            guard vis.width > 1, vis.height > 1 else { return }
            ctx.saveGState()
            ctx.translateBy(x: 0, y: vis.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img, in: CGRect(x: vis.minX, y: 0, width: vis.width, height: vis.height))
            ctx.restoreGState()
        } else {
            // 폴백: 반투명 검정
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
            ctx.fill(r)
        }
    }
}
