import AppKit
import CoreGraphics
import ScreenCaptureKit

/// 캡처 대상 창 정보
public struct WindowInfo {
    public let id: CGWindowID
    public let pid: pid_t
    public let ownerName: String
    public let name: String?
    /// CG 좌표(좌하단 원점) 기준 프레임. 섀도우 제외.
    public let bounds: CGRect

    public var title: String { name ?? "(제목 없음)" }
    public var listLabel: String {
        "\(ownerName) — \(title) [\(Int(bounds.width))×\(Int(bounds.height))]  id=\(id)"
    }
}

public enum CaptureError: Error, LocalizedError {
    case noDisplays
    case windowNotFound(CGWindowID)
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplays: return "캡처 가능한 디스플레이가 없습니다. (화면 녹화 권한 확인)"
        case .windowNotFound(let id): return "창(id=\(id))을 찾을 수 없습니다."
        case .captureFailed(let m): return "캡처 실패: \(m)"
        }
    }
}

/// ScreenCaptureKit 기반 캡처 엔진.
/// 외부 API는 CG 좌표(좌하단 원점)를 사용하고, 내부에서 SCK의 디스플레이 로컬 좌상단 원점 좌표로 변환한다.
public enum CaptureEngine {

    private static var cachedContent: SCShareableContent?

    /// 공유 가능한 콘텐츠(디스플레이/창 목록) 로드 — 캐시됨
    @discardableResult
    public static func loadShareableContent(force: Bool = false) async throws -> SCShareableContent {
        if let c = cachedContent, !force { return c }
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cachedContent = c
        return c
    }

    /// 캐시 초기화 (새 창이 떴을 때 등)
    public static func invalidateContentCache() { cachedContent = nil }

    // MARK: - 디스플레이 좌표 유틸

    /// 활성 디스플레이들의 CG bounds 목록
    public static func activeDisplayBounds() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return (0..<Int(count)).map { CGDisplayBounds(ids[$0]) }
    }

    /// 전체 스크린 합집합 프레임 (CG 좌표)
    public static var unionDisplayBounds: CGRect {
        activeDisplayBounds().reduce(CGRect.zero) { $0.union($1) }
    }

    private static func displayScale(_ displayID: CGDirectDisplayID) -> CGFloat {
        let b = CGDisplayBounds(displayID)
        guard b.width > 0 else { return 2 }
        let pw = CGFloat(CGDisplayPixelsWide(displayID))
        let scale = pw / b.width
        return scale > 1.4 ? scale : 1
    }

    // MARK: - 비동기 캡처

    /// 화면의 지정 영역(CG 좌표)을 캡처한다. 여러 디스플레이에 걸쳐도 합성해 반환.
    public static func captureRegionAsync(_ rect: CGRect) async throws -> CGImage {
        guard !rect.isEmpty, rect.width > 0, rect.height > 0 else {
            throw CaptureError.captureFailed("빈 영역")
        }
        let content = try await loadShareableContent()
        let displays = content.displays
        guard !displays.isEmpty else { throw CaptureError.noDisplays }

        var slices: [(display: SCDisplay, cgBounds: CGRect, scale: CGFloat)] = []
        for d in displays {
            let b = CGDisplayBounds(d.displayID)
            if rect.intersects(b) {
                slices.append((d, b, displayScale(d.displayID)))
            }
        }
        guard !slices.isEmpty else { throw CaptureError.captureFailed("영역이 어떤 디스플레이에도 걸치지 않습니다") }

        // 기준 scale은 최댓값(품질 우선). 혼합 배율(1x+2x) 영역에서 2x가 다운샘플되지 않게 하고,
        // 모든 배치 오프셋을 이 하나의 scale 픽셀 공간에서 정수 정렬해 1px 이음새를 막는다.
        let refScale = slices.map { $0.scale }.max() ?? 2
        let outW = max(1, Int((rect.width * refScale).rounded()))
        let outH = max(1, Int((rect.height * refScale).rounded()))

        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8,
                                  bytesPerRow: outW * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.captureFailed("CGContext 생성 실패")
        }
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

        for s in slices {
            let inter = rect.intersection(s.cgBounds)
            guard inter.width > 0, inter.height > 0 else { continue }
            // 배치 rect의 모서리를 기준 scale 픽셀 공간에서 반올림 — 인접 슬라이스가 경계에서
            // 정확히 맞닿는다(슬라이스별 개별 반올림 누적로 생기던 1px 갭 제거)
            let pxMinX = ((inter.minX - rect.minX) * refScale).rounded(.down)
            let pxMinY = ((inter.minY - rect.minY) * refScale).rounded(.down)
            let pxMaxX = ((inter.maxX - rect.minX) * refScale).rounded(.down)
            let pxMaxY = ((inter.maxY - rect.minY) * refScale).rounded(.down)
            let dest = CGRect(x: pxMinX, y: pxMinY, width: pxMaxX - pxMinX, height: pxMaxY - pxMinY)
            // dest를 다시 논리 좌표로 되돌려 디스플레이 로컬 소스 rect를 만든다 (정렬 일관성 유지)
            let gMinX = rect.minX + dest.minX / refScale
            let gMinY = rect.minY + dest.minY / refScale
            let gW = dest.width / refScale, gH = dest.height / refScale
            let sourceRect = CGRect(x: gMinX - s.cgBounds.minX,
                                    y: s.cgBounds.maxY - (gMinY + gH),
                                    width: gW,
                                    height: gH)
            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            // 각 슬라이스는 자체 scale로 캡처하고, 캔버스(dest)에 기준 scale 크기로 배치한다
            config.width = max(1, Int((dest.width * s.scale / refScale).rounded()))
            config.height = max(1, Int((dest.height * s.scale / refScale).rounded()))
            config.showsCursor = false
            let filter = SCContentFilter(display: s.display, excludingWindows: [])
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            // 출력 비트맵 캔버스는 좌하단 원점(bottom-up) — rect.minY를 기준으로 아래에서 위로 배치한다.
            // (rect.maxY 기준 top-down 거리로 넣으면 슬라이스가 상하 반전돼 합성됨)
            ctx.draw(img, in: dest)
        }
        guard let out = ctx.makeImage() else { throw CaptureError.captureFailed("이미지 합성 실패") }
        return out
    }

    /// 전체 화면 캡처. `screenIndex`가 nil이면 모든 디스플레이 합집합, 지정하면 해당 디스플레이만.
    /// - Throws: `screenIndex`가 범위 밖이면 조용한 합집합 폴백 대신 실패로 알린다.
    public static func captureFullScreenAsync(screenIndex: Int? = nil) async throws -> CGImage {
        let content = try await loadShareableContent()
        let rect: CGRect
        if let idx = screenIndex {
            guard content.displays.indices.contains(idx) else {
                throw CaptureError.captureFailed("--screen \(idx): 해당 디스플레이가 없습니다")
            }
            rect = CGDisplayBounds(content.displays[idx].displayID)
        } else {
            rect = content.displays
                .map { CGDisplayBounds($0.displayID) }
                .reduce(CGRect.zero) { $0.union($1) }
        }
        return try await captureRegionAsync(rect)
    }

    /// 창 하나를 캡처한다 (ScreenCaptureKit의 desktopIndependentWindow 방식)
    public static func captureWindowAsync(_ id: CGWindowID) async throws -> CGImage {
        let content = try await loadShareableContent()
        guard let w = content.windows.first(where: { $0.windowID == id }) else {
            throw CaptureError.windowNotFound(id)
        }
        // 창이 속한 디스플레이의 배율로 출력 픽셀 크기 결정
        let scale: CGFloat = {
            let f = CGRect(x: w.frame.origin.x, y: w.frame.origin.y, width: w.frame.width, height: w.frame.height)
            for d in content.displays {
                let b = CGDisplayBounds(d.displayID)
                if b.intersects(f) { return displayScale(d.displayID) }
            }
            return 2
        }()
        let config = SCStreamConfiguration()
        config.width = max(1, Int((w.frame.width * scale).rounded()))
        config.height = max(1, Int((w.frame.height * scale).rounded()))
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: w)
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw CaptureError.captureFailed("창 캡처 실패: \(error.localizedDescription)")
        }
    }

    // MARK: - 동기 래퍼 (CLI 전용 — 세마포어로 메인 스레드를 블록하므로 GUI는 async API를 쓸 것)

    public static func captureRegion(_ rect: CGRect) -> CGImage? {
        syncResult { try await captureRegionAsync(rect) }
    }

    public static func captureFullScreen(screenIndex: Int? = nil) -> CGImage? {
        syncResult { try await captureFullScreenAsync(screenIndex: screenIndex) }
    }

    public static func captureWindow(_ id: CGWindowID) -> CGImage? {
        syncResult { try await captureWindowAsync(id) }
    }

    private static func syncResult(_ body: @escaping () async throws -> CGImage) -> CGImage? {
        let sem = DispatchSemaphore(value: 0)
        var result: CGImage?
        Task {
            do {
                result = try await body()
            } catch {
                NSLog("SnapCap 캡처 오류: \(error.localizedDescription)")
            }
            sem.signal()
        }
        sem.wait()
        return result
    }

    // MARK: - 창 목록

    /// 현재 화면에 보이는 일반 창 목록 (CGWindowList 기반, z-order 상위부터).
    public static func onScreenWindows(minSize: CGFloat = 60) -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo(
            [.excludeDesktopElements, .optionOnScreenOnly], kCGNullWindowID
        ) as? [[String: Any]] else { return [] }

        var result: [WindowInfo] = []
        for dict in raw {
            let layer = dict[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }
            let alpha = dict[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.01 else { continue }

            let id = (dict[kCGWindowNumber as String] as? Int).flatMap { CGWindowID(exactly: $0) } ?? 0
            let pid = dict[kCGWindowOwnerPID as String] as? Int ?? 0
            let owner = dict[kCGWindowOwnerName as String] as? String ?? "?"
            let name = dict[kCGWindowName as String] as? String

            var bounds = CGRect.zero
            if let b = dict[kCGWindowBounds as String] as? [String: CGFloat] {
                bounds = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0,
                                width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            }
            guard bounds.width >= minSize, bounds.height >= minSize, id != 0 else { continue }
            result.append(WindowInfo(id: id, pid: pid_t(pid), ownerName: owner,
                                     name: name, bounds: bounds))
        }
        return result
    }

    /// 창 목록에서 글로벌 좌표 한 점 아래에 있는(가장 위에 있는) 창을 찾는다.
    public static func window(at globalPoint: CGPoint, in windows: [WindowInfo]) -> WindowInfo? {
        windows.first { $0.bounds.contains(globalPoint) }
    }

    /// 캡처된 이미지가 논리 좌표(logicalWidth) 대비 몇 배 픽셀인지 추정 (1 or 2)
    public static func estimatePixelScale(image: CGImage, logicalWidth: CGFloat) -> CGFloat {
        guard logicalWidth > 0 else { return 1 }
        let ratio = CGFloat(image.width) / logicalWidth
        return ratio < 1.5 ? 1 : 2
    }
}
