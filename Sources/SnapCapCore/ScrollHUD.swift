import AppKit

/// 스크롤 캡처 진행 상태를 보여주는 작은 패널 (비활성화형, 취소 버튼 포함)
public final class ScrollHUD {

    public var onRequestCancel: () -> Void = {}

    private var panel: NSPanel?
    private var statusLabel: NSTextField?
    private var progressLabel: NSTextField?

    public init() {}

    /// `near`(CG 좌표 영역) 근처에 표시
    public func show(near rect: CGRect, message: String = "스크롤 캡처 중… (캡처될 영역을 건드리지 마세요)") {
        close()
        let size = NSSize(width: 360, height: 84)
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.maxY + 24)
        let union = CaptureEngine.unionDisplayBounds
        origin.x = max(union.minX + 8, min(origin.x, union.maxX - size.width - 8))
        origin.y = max(union.minY + 8, min(origin.y, union.maxY - size.height - 8))

        let p = NSPanel(contentRect: NSRect(origin: origin, size: size),
                        styleMask: [.titled, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.worksWhenModal = true

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)

        let msg = NSTextField(labelWithString: message)
        msg.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let prog = NSTextField(labelWithString: "준비 중…")
        prog.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        prog.textColor = .secondaryLabelColor
        let btn = NSButton(title: "중단", target: self, action: #selector(cancelTapped))
        btn.bezelStyle = .rounded
        btn.controlSize = .small

        stack.addArrangedSubview(msg)
        stack.addArrangedSubview(prog)
        stack.addArrangedSubview(btn)
        p.contentView = stack
        p.orderFrontRegardless()
        panel = p
        statusLabel = msg
        progressLabel = prog
    }

    public func update(progress step: Int, height: Int) {
        progressLabel?.stringValue = "스텝 \(step) — 누적 높이 \(height)px"
    }

    public func update(message: String) {
        statusLabel?.stringValue = message
    }

    public func close() {
        panel?.orderOut(nil)
        panel = nil
        statusLabel = nil
        progressLabel = nil
    }

    @objc private func cancelTapped() {
        onRequestCancel()
    }
}
