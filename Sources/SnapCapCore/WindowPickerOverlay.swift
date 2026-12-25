import AppKit

/// 전체 화면 오버레이에서 마우스 아래 창을 강조하고 클릭으로 캡처 대상 창을 고른다.
public final class WindowPickerOverlay {

    /// 자가 수명 관리: show()부터 pick() 콜백 완료까지 인스턴스를 스스로 보관한다.
    /// (RegionOverlay.live와 동일한 dealloc 문제 — 호출부가 참조를 버리면 mouseDown/Esc가 no-op)
    private static var live: [ObjectIdentifier: WindowPickerOverlay] = [:]

    /// nil이면 취소
    public var onPick: (WindowInfo?) -> Void = { _ in }

    private var windows: [OverlayWindow] = []
    private var views: [WindowPickerView] = []
    var windowInfos: [WindowInfo] = []
    public private(set) var isShowing = false

    public init() {}

    public func show() {
        guard !isShowing else { return }
        isShowing = true
        Self.live[ObjectIdentifier(self)] = self
        windowInfos = CaptureEngine.onScreenWindows()

        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.level = .screenSaver
            w.hasShadow = false
            w.acceptsMouseMovedEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = WindowPickerView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.picker = self
            v.screenFrame = screen.frame
            w.contentView = v
            w.makeKeyAndOrderFront(nil)
            windows.append(w)
            views.append(v)
        }
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.pointingHand.push()
        // 커서 위치 창을 먼저 강조
        updateHover()
        views.first?.window?.makeFirstResponder(views.first)
    }

    func refreshAll() {
        for v in views { v.needsDisplay = true }
    }

    /// 커서 위치의 창을 찾아 강조 상태를 갱신
    func updateHover() {
        let p = NSEvent.mouseLocation
        let hovered = CaptureEngine.window(at: p, in: windowInfos)
        for v in views {
            v.highlight = hovered
        }
        refreshAll()
    }

    func pick(_ info: WindowInfo?) {
        guard isShowing else { return }
        isShowing = false
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        views.removeAll()
        NSCursor.pop()
        let cb = onPick
        let key = ObjectIdentifier(self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            cb(info)
            Self.live[key] = nil   // 콜백 완료 시점에 해제 — 여기서 self 수명이 끝난다
        }
    }
}

final class WindowPickerView: NSView {

    weak var picker: WindowPickerOverlay?
    var screenFrame: CGRect = .zero
    var highlight: WindowInfo?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    private func globalToLocalRect(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - screenFrame.minX, y: screenFrame.maxY - r.maxY,
               width: r.width, height: r.height)
    }

    override func mouseMoved(with event: NSEvent) { picker?.updateHover() }
    override func mouseDragged(with event: NSEvent) { picker?.updateHover() }

    override func mouseDown(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        picker?.pick(CaptureEngine.window(at: p, in: picker?.windowInfos ?? []))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { picker?.pick(nil) }   // Esc
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setFillColor(NSColor(white: 0, alpha: 0.34).cgColor)
        ctx.fill(bounds)

        guard let hl = highlight else { return }
        let local = globalToLocalRect(hl.bounds)
        guard local.intersects(bounds) else { return }

        // 강조 영역은 원본이 보이도록 지우고 테두리 + 라벨
        ctx.setBlendMode(.clear)
        ctx.fill(local)
        ctx.setBlendMode(.normal)

        // 강조 — 2pt systemBlue 라운드 8 + 흰 1pt 내곽 (Apple 톤의 얇은 이중 스트로크)
        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setLineWidth(2)
        ctx.addPath(NSBezierPath(roundedRect: local.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).cgPath)
        ctx.strokePath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(NSBezierPath(roundedRect: local.insetBy(dx: 2.5, dy: 2.5), xRadius: 6, yRadius: 6).cgPath)
        ctx.strokePath()

        // 창 이름 라벨 — systemBlue 캡슐(라운드 6) + 흰 텍스트
        let label = (hl.name.map { "\(hl.ownerName) — \($0)" } ?? hl.ownerName) as NSString
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attrs)
        var labelRect = CGRect(x: local.minX + 4, y: local.minY + 4,
                               width: min(size.width + 20, bounds.width - 20), height: size.height + 10)
        if labelRect.minY < 6 { labelRect.origin.y = local.minY + 6 }
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        let rounded = NSBezierPath(roundedRect: labelRect, xRadius: 6, yRadius: 6)
        ctx.addPath(rounded.cgPath)
        ctx.fillPath()
        label.draw(in: labelRect.insetBy(dx: 10, dy: 5), withAttributes: attrs)
    }
}
