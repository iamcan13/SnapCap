import AppKit

/// plain NSWindow + .borderless는 canBecomeKey == false(AppKit 표준 동작)라 key 상태가 될 수 없어
/// keyDown(Esc)·mouseMoved 수신이 보장되지 않는다. 오버레이용 서브클래스가 key가 될 수 있게 허용한다.
final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// 전체 화면 오버레이에서 영역을 드래그해 선택한다. 확정 시 CG 좌표(CGRect, 좌하단 원점)로 콜백.
public final class RegionOverlay {

    /// 자가 수명 관리: show()부터 finish() 콜백 완료까지 인스턴스를 스스로 보관한다.
    /// 뷰의 역참조는 weak이고 onFinish 클로저는 self를 캡처하지 않아, 호출부가 참조를
    /// 보관하지 않으면 액션 함수가 반환하는 순간 dealloc되어 mouseUp/Esc의 finish가 영구 no-op이 된다.
    private static var live: [ObjectIdentifier: RegionOverlay] = [:]

    /// rect가 nil이면 취소
    public var onFinish: (CGRect?) -> Void = { _ in }

    private var windows: [OverlayWindow] = []
    private var views: [RegionOverlayView] = []
    public private(set) var isShowing = false

    public init() {}

    public func show() {
        guard !isShowing else { return }
        isShowing = true
        Self.live[ObjectIdentifier(self)] = self
        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.level = .screenSaver
            w.hasShadow = false
            w.acceptsMouseMovedEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = RegionOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.overlay = self
            v.screenFrame = screen.frame
            w.contentView = v
            w.makeKeyAndOrderFront(nil)
            windows.append(w)
            views.append(v)
        }
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()
        // borderless 오버레이는 makeKeyAndOrderFront만으로 key를 얻지 못하는 경우가 있다.
        // key가 아니면 Esc(keyDown)도 안 먹으므로 커서 위치 스크린의 오버레이를 명시적으로 key로 만든다.
        let cursorScreenIndex = NSScreen.screens.firstIndex { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.screens.firstIndex(where: { $0.frame == NSScreen.main?.frame }) ?? 0
        if windows.indices.contains(cursorScreenIndex) {
            windows[cursorScreenIndex].makeKey()
        } else {
            windows.last?.makeKey()
        }
        views.first?.window?.makeFirstResponder(views.first)
    }

    func refreshAll() {
        for v in views { v.needsDisplay = true }
    }

    /// rect가 nil이면 취소. 오버레이를 닫고 잠시 뒤 콜백(오버레이가 캡처에 안 찍히도록).
    func finish(_ rect: CGRect?) {
        guard isShowing else { return }
        isShowing = false
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        views.removeAll()
        NSCursor.pop()
        let cb = onFinish
        let key = ObjectIdentifier(self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            cb(rect)
            Self.live[key] = nil   // 콜백 완료 시점에 해제 — 여기서 self 수명이 끝난다
        }
    }
}

final class RegionOverlayView: NSView {

    weak var overlay: RegionOverlay?
    /// 글로벌 CG 좌표(좌하단 원점) 기준 자기 스크린 프레임
    var screenFrame: CGRect = .zero

    private var dragStart: CGPoint?
    /// (테스트 하니스에서 시각 검증할 수 있도록 internal)
    var currentRect: CGRect = .zero
    var mousePos: CGPoint?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    // 글로벌 좌표 → 뷰 로컬(top-down) 좌표
    func globalToLocalPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }
    func globalToLocalRect(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - screenFrame.minX, y: screenFrame.maxY - r.maxY,
               width: r.width, height: r.height)
    }

    private func eventToGlobal(_ e: NSEvent) -> CGPoint {
        guard let w = window else { return .zero }
        let loc = e.locationInWindow
        return w.convertToScreen(NSRect(origin: loc, size: .zero)).origin
    }

    private func rectBetween(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    // MARK: - 이벤트

    override func mouseDown(with event: NSEvent) {
        dragStart = eventToGlobal(event)
        currentRect = .zero
        needsDisplay = true
        overlay?.refreshAll()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        mousePos = eventToGlobal(event)
        currentRect = rectBetween(start, mousePos!)
        needsDisplay = true
        overlay?.refreshAll()
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        let rect = rectBetween(start, eventToGlobal(event))
        let ok = rect.width >= 6 && rect.height >= 6
        overlay?.finish(ok ? rect.integral : nil)
    }

    override func mouseMoved(with event: NSEvent) {
        mousePos = eventToGlobal(event)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // Esc
            overlay?.finish(nil)
        }
    }

    // MARK: - 그리기

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setFillColor(NSColor(white: 0, alpha: 0.28).cgColor)
        ctx.fill(bounds)

        // 크로스헤어 가이드 (드래그 전) — 1px 흰 0.4
        if currentRect.isEmpty, let m = mousePos {
            let local = globalToLocalPoint(m)
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.4).cgColor)
            ctx.setLineWidth(1)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: local.x, y: 0))
            ctx.addLine(to: CGPoint(x: local.x, y: bounds.height))
            ctx.move(to: CGPoint(x: 0, y: local.y))
            ctx.addLine(to: CGPoint(x: bounds.width, y: local.y))
            ctx.strokePath()
        }

        guard !currentRect.isEmpty else { return }
        let local = globalToLocalRect(currentRect)

        // 선택 영역은 원본이 그대로 보이도록 지우기
        ctx.setBlendMode(.clear)
        ctx.fill(local)
        ctx.setBlendMode(.normal)

        // 테두리 — Screenshot.app 톤의 얇고 정밀한 이중 스트로크: 어두운 외곽 1pt + 흰 1.5pt
        ctx.setStrokeColor(NSColor(white: 0, alpha: 0.5).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(local.insetBy(dx: -1.25, dy: -1.25))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(local)

        // 크기 라벨 — 선택 영역 하단-우측 바깥 8pt 간격, 캡슐(라운드 5, 흰 배경 0.95, 검정 monospacedDigit 12)
        let label = "\(Int(currentRect.width)) × \(Int(currentRect.height))" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.black,
        ]
        let size = label.size(withAttributes: attrs)
        var labelRect = CGRect(x: 0, y: 0, width: size.width + 16, height: size.height + 8)
        labelRect.origin.x = max(8, min(local.maxX - labelRect.width, bounds.maxX - labelRect.width - 8))
        labelRect.origin.y = local.maxY + 8
        if labelRect.maxY > bounds.maxY - 8 { labelRect.origin.y = local.minY - labelRect.height - 8 }   // 아래 공간 없으면 위로
        if labelRect.minY < 8 { labelRect.origin.y = local.maxY - labelRect.height - 8 }                 // 그래도 안 되면 내부
        ctx.setFillColor(NSColor(white: 1, alpha: 0.95).cgColor)
        ctx.addPath(NSBezierPath(roundedRect: labelRect, xRadius: 5, yRadius: 5).cgPath)
        ctx.fillPath()
        label.draw(at: CGPoint(x: labelRect.midX - size.width / 2, y: labelRect.midY - size.height / 2),
                   withAttributes: attrs)
    }
}
