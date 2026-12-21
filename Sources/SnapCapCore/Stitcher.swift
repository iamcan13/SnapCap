import CoreGraphics
import Foundation

/// 연속 스크린샷 프레임을 세로로 이어 붙이는 스티처.
/// 프레임 간 시프트(스크롤량)를 회색조 다운샘플 매칭으로 찾아 중복 없이 누적한다.
public struct Stitcher {

    public enum AppendOutcome {
        /// 새 내용 `pixels`(논리 프레임 행 수)만큼 추가됨
        case appended(shift: Int)
        /// 새 프레임이 이전과 동일(스크롤 없음)
        case duplicate
        /// 매칭 신뢰 실패 (화면이 애니메이션 중 등) — 프레임 무시됨
        case unreliable
        /// 프레임 크기가 달라 스티칭 불가 → 종료해야 함
        case sizeMismatch
    }

    // 누적: (프레임 이미지, top-down 오프셋)
    private(set) var frames: [(image: CGImage, offset: Int)] = []
    private(set) var totalHeight = 0
    private(set) var frameWidth = 0
    private(set) var frameHeight = 0

    private var lastGray: GrayFrame?

    /// 다운샘플 배율 (gray 한 픽셀당 프레임 픽셀 수)
    private let downsample = 4
    /// 매칭에 필요한 최소 오버랩 (gray 행 수)
    private let minOverlapRows = 30
    /// 평균 밝기 차이가 이 값을 넘으면 매칭 불신뢰 (0..255)
    private let reliabilityThreshold: Float = 22

    public init() {}

    /// 다음 프레임을 추가한다.
    public mutating func append(_ frame: CGImage) -> AppendOutcome {
        guard let gray = GrayFrame(image: frame, downsample: downsample),
              gray.width >= 4, gray.height >= minOverlapRows * 2 else { return .sizeMismatch }

        if frames.isEmpty {
            frames.append((frame, 0))
            totalHeight = frame.height
            frameWidth = frame.width
            frameHeight = frame.height
            lastGray = gray
            return .appended(shift: frame.height)
        }
        guard frame.width == frameWidth, frame.height == frameHeight else { return .sizeMismatch }
        guard let prev = lastGray else { return .sizeMismatch }

        let s = findShift(new: gray, prev: prev)
        guard let shift = s else { return .unreliable }
        if shift <= 0 {
            lastGray = gray   // 같은 내용이어도 최신 프레임으로 유지(미세 변화 대응)
            return .duplicate
        }
        // shift는 gray(4배 다운샘플) 행 단위 — 프레임 픽셀로 환산해야 한다
        let scrollPx = shift * downsample
        // 새 프레임 top-down 오프셋 = 기존 총높이 − 오버랩 (오버랩 = frameHeight − scrollPx)
        frames.append((frame, totalHeight + scrollPx - frameHeight))
        totalHeight += scrollPx
        lastGray = gray
        return .appended(shift: scrollPx)
    }

    /// 매칭이 신뢰할 수 있는 최대 스크롤 픽셀(프레임 픽셀 단위).
    /// 탐색 밴드(new.height − minOverlapRows, 안전 마진 8행)를 벗어나는 스크롤은
    /// 오버랩이 부족해 매칭이 엉뚱한 위치에서 성공 → 이어붙이기가 조용히 어긋난다.
    public func maxScrollPixels(framePixelHeight: Int) -> Int {
        let bandRows = max(0, framePixelHeight / downsample - minOverlapRows - 8)
        return bandRows * downsample
    }

    /// 새 프레임이 이전 프레임에서 얼마나 위로 이동했는지(=스크롤 픽셀, gray 단위 × downsample) 탐색.
    /// 새 프레임 행 y ≡ 이전 프레임 행 y + s (s = 스크롤량)
    private func findShift(new: GrayFrame, prev: GrayFrame) -> Int? {
        let bandMax = new.height - minOverlapRows
        guard bandMax > 0 else { return nil }

        // coarse 탐색
        var best = (s: 0, score: Float.greatestFiniteMagnitude)
        for s in stride(from: 0, through: bandMax, by: 3) {
            let score = diffScore(new: new, prev: prev, shift: s)
            if score < best.score { best = (s, score) }
        }
        // fine 탐색
        let lo = max(0, best.s - 3), hi = min(bandMax, best.s + 3)
        for s in lo...hi {
            let score = diffScore(new: new, prev: prev, shift: s)
            if score < best.score { best = (s, score) }
        }
        guard best.score < reliabilityThreshold else { return nil }
        return best.s
    }

    private func diffScore(new: GrayFrame, prev: GrayFrame, shift: Int) -> Float {
        let overlap = new.height - shift
        guard overlap >= minOverlapRows else { return .greatestFiniteMagnitude }
        var total: Float = 0
        var n = 0
        // 오버랩 전체를 샘플링 (최대 40행)
        let step = max(1, overlap / 40)
        var y = 0
        while y < overlap {
            let rowNew = y * new.width
            let rowPrev = (y + shift) * prev.width
            var x = 0
            while x < new.width {
                total += abs(Float(new.data[rowNew + x]) - Float(prev.data[rowPrev + x]))
                x += 2
            }
            n += new.width / 2
            y += step
        }
        return n > 0 ? total / Float(n) : .greatestFiniteMagnitude
    }

    /// 누적 프레임을 하나의 이미지로 합성한다. 프레임 순서대로 아래에 덮어 그린다.
    public func compose() -> CGImage? {
        guard !frames.isEmpty else { return nil }
        let w = frameWidth, h = totalHeight
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        for f in frames.reversed() {
            // top-down 오프셋 → CG 좌하단 원점 y 변환
            let y = CGFloat(totalHeight - f.offset - f.image.height)
            ctx.draw(f.image, in: CGRect(x: 0, y: y, width: CGFloat(w), height: CGFloat(f.image.height)))
        }
        return ctx.makeImage()
    }
}

/// 회색조 다운샘플 프레임 (매칭용) — RGBA 렌더 후 루미넌스 계산
struct GrayFrame {
    let width: Int
    let height: Int
    let data: [UInt8]

    init?(image: CGImage, downsample: Int) {
        let w = max(1, image.width / downsample)
        let h = max(1, image.height / downsample)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let buf = ctx.data else { return nil }
        let px = buf.assumingMemoryBound(to: UInt8.self)
        var gray = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Float(px[i * 4]), g = Float(px[i * 4 + 1]), b = Float(px[i * 4 + 2])
            gray[i] = UInt8(min(255, (0.299 * r + 0.587 * g + 0.114 * b).rounded()))
        }
        self.width = w
        self.height = h
        self.data = gray
    }
}
