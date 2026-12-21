import AppKit
import CoreGraphics
import Foundation

/// 스크롤 입력 이벤트 주입 (접근성 권한 필요)
enum InputInjector {

    /// 마우스 포인터 이동
    static func movePointer(_ point: CGPoint) {
        let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                        mouseCursorPosition: point, mouseButton: .left)
        e?.post(tap: .cghidEventTap)
    }

    /// 수직 픽셀 스크롤. 양수 = 아래로.
    static func scrollPixels(_ pixels: CGFloat) {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                        wheelCount: 1, wheel1: Int32(-pixels), wheel2: 0, wheel3: 0)
        e?.post(tap: .cghidEventTap)
    }
}

/// 자동 스크롤 + 반복 캡처 + 스티칭으로 긴 화면을 한 장으로 캡처한다.
public final class ScrollCapture {

    public struct Options {
        /// 캡처할 영역 (CG 좌표)
        public var rect: CGRect
        public var maxSteps = 30
        /// 스크롤 사이 대기 시간
        public var pause: TimeInterval = 0.35
        /// 스크롤 픽셀 (nil이면 영역 높이의 70%)
        public var scrollPixels: Int?
        public var onFinish: (Result<CGImage, Error>) -> Void = { _ in }
        /// 스텝 진행 콜백 (스텝 수, 누적 결과 높이)
        public var onProgress: (_ step: Int, _ resultHeight: Int) -> Void = { _, _ in }

        public init(rect: CGRect, maxSteps: Int = 30, pause: TimeInterval = 0.35,
                    scrollPixels: Int? = nil,
                    onFinish: @escaping (Result<CGImage, Error>) -> Void = { _ in },
                    onProgress: @escaping (_ step: Int, _ resultHeight: Int) -> Void = { _, _ in }) {
            self.rect = rect
            self.maxSteps = maxSteps
            self.pause = pause
            self.scrollPixels = scrollPixels
            self.onFinish = onFinish
            self.onProgress = onProgress
        }
    }

    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func requestCancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private func isCancelledNow() -> Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }

    private func mainThread(_ f: @escaping () -> Void) {
        DispatchQueue.main.async(execute: f)
    }

    /// 백그라운드에서 캡처 루프를 시작한다.
    public func run(_ options: Options) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.execute(options)
        }
    }

    private func execute(_ o: Options) {
        guard o.rect.width > 4, o.rect.height > 4 else {
            mainThread { o.onFinish(.failure(CaptureError.captureFailed("영역이 너무 작습니다"))) }
            return
        }
        // 재사용 인스턴스 대응: 이전 세션의 requestCancel 잔여가 새 세션 첫 프레임 전에
        // 루프를 탈출시키는 것을 막는다 — 세션 시작 시 취소 플래그를 리셋.
        lock.lock(); cancelled = false; lock.unlock()
        var scrollPx = CGFloat(o.scrollPixels ?? max(80, Int(o.rect.height * 0.7)))

        // 스크롤이 해당 영역 위 요소에 전달되도록 포인터를 영역 중앙으로
        InputInjector.movePointer(CGPoint(x: o.rect.midX, y: o.rect.midY))
        Thread.sleep(forTimeInterval: 0.12)

        var stitcher = Stitcher()
        var noContentCount = 0
        var step = 0

        while step < o.maxSteps {
            if isCancelledNow() { break }

            guard let frame = CaptureEngine.captureRegion(o.rect) else {
                mainThread { o.onFinish(.failure(CaptureError.captureFailed("프레임 캡처 실패"))) }
                return
            }
            // 첫 프레임 실제 픽셀 높이로 스크롤량을 매칭 탐색 밴드 안으로 클램프 —
            // 밴드를 넘는 스크롤은 매칭이 어긋나 이어붙이기가 깨진다
            if stitcher.frames.isEmpty {
                let maxScroll = CGFloat(stitcher.maxScrollPixels(framePixelHeight: frame.height))
                scrollPx = min(scrollPx, maxScroll)
                if scrollPx < 40 {
                    mainThread { o.onFinish(.failure(CaptureError.captureFailed("영역이 너무 작습니다"))) }
                    return
                }
            }
            switch stitcher.append(frame) {
            case .appended:
                noContentCount = 0
            case .duplicate:
                noContentCount += 1
            case .unreliable:
                // 화면이 애니메이션 중일 수 있음 — 조금 기다렸다 한 번 더 시도
                Thread.sleep(forTimeInterval: 0.3)
                if let f2 = CaptureEngine.captureRegion(o.rect),
                   case .appended = stitcher.append(f2) {
                    noContentCount = 0
                } else {
                    noContentCount += 1
                }
            case .sizeMismatch:
                break
            }

            let h = stitcher.totalHeight
            let s = step + 1
            mainThread { o.onProgress(s, h) }

            if noContentCount >= 2 { break }
            step += 1
            if step >= o.maxSteps { break }
            if isCancelledNow() { break }

            InputInjector.scrollPixels(scrollPx)
            Thread.sleep(forTimeInterval: o.pause)
        }

        if let image = stitcher.compose() {
            mainThread { o.onFinish(.success(image)) }
        } else {
            mainThread { o.onFinish(.failure(CaptureError.captureFailed("스티칭 결과 생성 실패"))) }
        }
    }
}
