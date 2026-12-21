import AppKit

/// 단축키 캡처 컨트롤 — 클릭하면 포커스를 잡고 다음 키 조합을 기록.
/// NSTextField는 field editor가 keyDown을 가로채므로 커스텀 뷰로 직접 받는다.
final class KeyCaptureView: NSView {
    var onCapture: ((_ keyCode: Int, _ carbonModifiers: UInt32) -> Void)?
    var onClear: (() -> Void)?
    private var capturing = false
    private var displayText = ""

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    func setDisplay(_ text: String) {
        displayText = text
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let box = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        ctx.addPath(path.cgPath)
        ctx.setFillColor((capturing ? NSColor.controlAccentColor.withAlphaComponent(0.15)
                                    : NSColor.controlBackgroundColor).cgColor)
        ctx.fillPath()
        ctx.setStrokeColor((capturing ? NSColor.controlAccentColor
                                       : NSColor.separatorColor).cgColor)
        ctx.setLineWidth(capturing ? 2 : 1)
        ctx.addPath(path.cgPath)
        ctx.strokePath()

        let text = capturing ? "키를 누르세요… (⌘/⌥/⌃ 조합)" : displayText
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: capturing ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        let s = text as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
               withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        capturing = true
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        capturing = false
        needsDisplay = true
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard capturing else { return }
        // Delete: 단축키 해제
        if event.keyCode == 51 || event.keyCode == 117 {
            displayText = "(해제)"
            needsDisplay = true
            onClear?()
            window?.makeFirstResponder(nil)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else {
            NSSound.beep()   // ⌘/⌥/⌃ 조합만 허용
            return
        }
        let mods = HotKeyUtil.carbonModifiers(flags)
        displayText = HotKeyUtil.displayString(keyCode: UInt32(event.keyCode), modifiers: mods)
        needsDisplay = true
        onCapture?(Int(event.keyCode), mods)
        window?.makeFirstResponder(nil)
    }
}

/// 스크롤 문서용 flipped 뷰 (위→아래 배치)
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 설정 창 — 글로벌 단축키, 에디터 도구 키, 편집 기본값, 닫기 동작
public final class SettingsWindowController: NSWindowController {

    private var globalFields: [String: KeyCaptureView] = [:]
    private var editorFields: [String: NSTextField] = [:]
    private var copyOnCloseCheck: NSButton?

    private let globalTitles: [(String, String)] = [
        ("full", "전체 화면 캡처"),
        ("region", "영역 캡처"),
        ("window", "창 캡처"),
        ("scroll", "스크롤 캡처"),
        ("editLast", "마지막 캡처 편집"),
    ]

    public var onSettingsChanged: (() -> Void)?

    public init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "SnapCap 설정"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildContent(in: win)
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func buildContent(in win: NSWindow) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 640))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 520, height: 660))
        content.autoresizingMask = [.width]
        scroll.documentView = content
        win.contentView = scroll

        var y: CGFloat = 20
        let margin: CGFloat = 24
        let labelW: CGFloat = 150
        let fieldW: CGFloat = 140

        func addSectionTitle(_ text: String) {
            let t = NSTextField(labelWithString: text)
            t.font = NSFont.boldSystemFont(ofSize: 14)
            t.frame = NSRect(x: margin, y: y, width: 400, height: 22)
            content.addSubview(t)
            y += 32
        }

        func addRow(label: String, view: NSView, height: CGFloat = 26) {
            let l = NSTextField(labelWithString: label)
            l.font = NSFont.systemFont(ofSize: 13)
            l.frame = NSRect(x: margin, y: y + 2, width: labelW, height: 18)
            view.frame = NSRect(x: margin + labelW, y: y, width: fieldW, height: height)
            content.addSubview(l)
            content.addSubview(view)
            y += height + 8
        }

        // MARK: 글로벌 단축키
        addSectionTitle("글로벌 캡처 단축키 (박스 클릭 후 키 입력, Delete로 해제)")
        let s = SettingsManager.shared.settings
        for (id, title) in globalTitles {
            let field = KeyCaptureView()
            let binding = s.globalHotKeys[id] ?? SnapCapSettings.default().globalHotKeys[id]!
            field.setDisplay(binding.display)
            field.onCapture = { [weak self] kc, mods in
                self?.setGlobalKey(id: id, keyCode: kc, modifiers: mods)
            }
            field.onClear = { [weak self] in
                self?.clearGlobalKey(id: id)
            }
            globalFields[id] = field
            addRow(label: title, view: field, height: 28)
        }

        y += 8
        let resetBtn = NSButton(title: "기본값으로 초기화", target: self, action: #selector(resetHotKeys))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small
        resetBtn.frame = NSRect(x: margin + labelW, y: y, width: 140, height: 24)
        content.addSubview(resetBtn)
        y += 42

        // MARK: 에디터 도구 키
        addSectionTitle("에디터 도구 단축키 (단일 글자, 빈 값 = 해제)")
        for tool in EditorTool.uiTools where tool != .select {
            let field = NSTextField()
            field.isBordered = true
            field.isBezeled = true
            field.bezelStyle = .roundedBezel
            field.alignment = .center
            field.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
            field.stringValue = s.editorKeys[tool.rawValue] ?? ""
            field.tag = EditorTool.allCases.firstIndex(of: tool) ?? 0
            field.delegate = self
            editorFields[tool.rawValue] = field
            addRow(label: tool.label, view: field, height: 24)
        }

        y += 12

        // MARK: 편집 기본값
        addSectionTitle("편집 기본값")
        let d = s.editorDefaults

        let strokeSlider = NSSlider(value: d.strokeWidth, minValue: 1, maxValue: 16,
                                    target: self, action: #selector(defaultChanged))
        addRow(label: "선 굵기", view: strokeSlider, height: 24)
        let fontSlider = NSSlider(value: d.fontSize, minValue: 10, maxValue: 48,
                                  target: self, action: #selector(defaultChanged))
        addRow(label: "글자 크기", view: fontSlider, height: 24)
        let blurSlider = NSSlider(value: Double(d.blurRadius), minValue: 4, maxValue: 80,
                                  target: self, action: #selector(defaultChanged))
        blurSlider.identifier = NSUserInterfaceItemIdentifier("blur")
        addRow(label: "블러 반경(진짜 블러)", view: blurSlider, height: 24)
        let pxSlider = NSSlider(value: Double(d.pixelateCell), minValue: 4, maxValue: 60,
                                target: self, action: #selector(defaultChanged))
        pxSlider.identifier = NSUserInterfaceItemIdentifier("pixel")
        addRow(label: "모자이크 셀", view: pxSlider, height: 24)

        y += 6
        let check = NSButton(checkboxWithTitle: "편집기 닫을 때 클립보드로 자동 복사", target: self, action: #selector(copyOnCloseToggled(_:)))
        check.state = s.copyOnClose ? .on : .off
        check.frame = NSRect(x: margin, y: y, width: 400, height: 22)
        content.addSubview(check)
        copyOnCloseCheck = check
        y += 40

        content.frame = NSRect(x: 0, y: 0, width: 520, height: y + 10)
    }

    // MARK: 변경 처리

    private func setGlobalKey(id: String, keyCode: Int, modifiers: UInt32) {
        var s = SettingsManager.shared.settings
        s.globalHotKeys[id] = HotKeyBinding(keyCode: keyCode, modifiers: Int(modifiers))
        SettingsManager.shared.update(s)
        onSettingsChanged?()
    }

    private func clearGlobalKey(id: String) {
        var s = SettingsManager.shared.settings
        s.globalHotKeys[id] = HotKeyBinding(keyCode: 0, modifiers: 0)   // 해제
        SettingsManager.shared.update(s)
        onSettingsChanged?()
    }

    @objc private func resetHotKeys() {
        var s = SettingsManager.shared.settings
        s.globalHotKeys = SnapCapSettings.default().globalHotKeys
        SettingsManager.shared.update(s)
        for (id, field) in globalFields {
            field.setDisplay((s.globalHotKeys[id] ?? HotKeyBinding(keyCode: 0, modifiers: 0)).display)
        }
        onSettingsChanged?()
    }

    @objc private func defaultChanged(_ sender: NSSlider) {
        var s = SettingsManager.shared.settings
        if sender.identifier?.rawValue == "blur" {
            s.editorDefaults.blurRadius = Int(sender.doubleValue)
        } else if sender.identifier?.rawValue == "pixel" {
            s.editorDefaults.pixelateCell = Int(sender.doubleValue)
        } else if sender.maxValue > 20 {
            s.editorDefaults.fontSize = sender.doubleValue
        } else {
            s.editorDefaults.strokeWidth = sender.doubleValue
        }
        SettingsManager.shared.update(s)
    }

    @objc private func copyOnCloseToggled(_ sender: NSButton) {
        var s = SettingsManager.shared.settings
        s.copyOnClose = sender.state == .on
        SettingsManager.shared.update(s)
    }
}

extension SettingsWindowController: NSTextFieldDelegate {
    public func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              let entry = editorFields.first(where: { $0.value === field }) else { return }
        let toolKey = entry.key
        let value = field.stringValue.lowercased()
        if value.count > 1 {
            field.stringValue = String(value.suffix(1))
        }
        var s = SettingsManager.shared.settings
        // 빈 값 = 단축키 매핑 해제
        if let ch = field.stringValue.lowercased().first {
            s.editorKeys[toolKey] = String(ch)
        } else {
            s.editorKeys[toolKey] = ""
            field.placeholderString = "해제됨"
        }
        SettingsManager.shared.update(s)
    }
}
