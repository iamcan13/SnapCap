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

        let text = capturing ? "키를 누르세요… (⌘/⌥/⌃ 조합, Esc 취소, Delete 해제)" : displayText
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
        // Esc: 캡처 취소 (조합 무관하게 항상 탈출 가능)
        if event.keyCode == 53 {
            window?.makeFirstResponder(nil)
            return
        }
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

/// 편집 기본값 슬라이더 — 드래그 중엔 값 라벨만 실시간 갱신(continuous)하고,
/// 디스크 저장은 마우스 업/키보드 조작이 끝난 시점에 onEditEnd로 알려 딱 한 번만 한다.
final class ValueSlider: NSSlider {
    var onEditEnd: (() -> Void)?

    init(value: Double, minValue: Double, maxValue: Double, identifier: String,
         target: AnyObject?, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        self.minValue = minValue
        self.maxValue = maxValue
        self.doubleValue = value
        self.target = target
        self.action = action
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        isContinuous = true   // 드래그 중에도 액션 호출 — 우측 값 라벨 실시간 갱신용
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onEditEnd?()
    }

    override func keyDown(with event: NSEvent) {
        super.keyDown(with: event)   // 방향키 조정은 매 입력 액션 호출
        onEditEnd?()
    }
}

/// 설정 창 — 글로벌 단축키, 에디터 도구 키, 편집 기본값, 닫기 동작
public final class SettingsWindowController: NSWindowController {

    private var globalFields: [String: KeyCaptureView] = [:]
    private var editorFields: [String: NSTextField] = [:]
    private var copyOnCloseCheck: NSButton?
    /// 편집 기본값 슬라이더 우측의 값 라벨 (identifier별: stroke/font/blur/pixel)
    private var defaultValueLabels: [String: NSTextField] = [:]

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

        // 슬라이더 + 우측 monospacedDigit 값 라벨. 도구 팔레트와 IntensityRange 상수를 공유해
        // 설정 저장값이 팔레트 슬라이더 범위 밖에 놓이는 불일치를 막는다.
        func addSliderRow(label: String, id: String, value: Double, range: ClosedRange<Double>) {
            let sl = ValueSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                                 identifier: id, target: self, action: #selector(defaultChanged))
            sl.onEditEnd = { [weak self] in self?.defaultValueEditEnded() }
            let vl = NSTextField(labelWithString: "\(Int(value))")
            vl.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            vl.textColor = .secondaryLabelColor
            vl.alignment = .right
            vl.frame = NSRect(x: margin + labelW + fieldW + 12, y: y + 3, width: 42, height: 18)
            defaultValueLabels[id] = vl
            addRow(label: label, view: sl, height: 24)
            content.addSubview(vl)
        }
        addSliderRow(label: "선 굵기", id: "stroke", value: d.strokeWidth, range: 1.0...16.0)
        addSliderRow(label: "글자 크기", id: "font", value: d.fontSize, range: 10.0...48.0)
        addSliderRow(label: "블러 반경(진짜 블러)", id: "blur", value: Double(d.blurRadius), range: IntensityRange.blur)
        addSliderRow(label: "모자이크 셀", id: "pixel", value: Double(d.pixelateCell), range: IntensityRange.cell)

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
        let s = SettingsManager.shared.settings
        // 중복 조합 검사 — 같은 (keyCode, modifiers)가 다른 기능에 이미 바인딩돼 있으면
        // 두 번째 RegisterEventHotKey가 실패(-9878)하므로, 저장 전에 안내하고 보류한다.
        let dup = s.globalHotKeys.first { (key, binding) in
            key != id && binding.isActive && binding.keyCode == keyCode && binding.modifiers == Int(modifiers)
        }
        if let dupId = dup?.key {
            NSSound.beep()
            let dupTitle = globalTitles.first { $0.0 == dupId }?.1 ?? dupId
            globalFields[id]?.setDisplay("⚠︎ \(dupTitle)와 중복")
            return
        }
        var s2 = s
        s2.globalHotKeys[id] = HotKeyBinding(keyCode: keyCode, modifiers: Int(modifiers))
        SettingsManager.shared.update(s2)
        globalFields[id]?.setDisplay(s2.globalHotKeys[id]?.display ?? "")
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

    /// 슬라이더 드래그 중 — 디스크 쓰기 없이 값과 라벨만 갱신
    @objc private func defaultChanged(_ sender: NSSlider) {
        var s = SettingsManager.shared.settings
        switch sender.identifier?.rawValue {
        case "blur": s.editorDefaults.blurRadius = Int(sender.doubleValue)
        case "pixel": s.editorDefaults.pixelateCell = Int(sender.doubleValue)
        case "font": s.editorDefaults.fontSize = sender.doubleValue
        default: s.editorDefaults.strokeWidth = sender.doubleValue
        }
        SettingsManager.shared.updateInMemory(s)
        if let id = sender.identifier?.rawValue {
            defaultValueLabels[id]?.stringValue = "\(Int(sender.doubleValue))"
        }
    }

    /// 드래그 종료(마우스 업/키보드 조작) 시점에만 저장 + 열려 있는 편집기에 기본값 반영
    private func defaultValueEditEnded() {
        SettingsManager.shared.save()
        onSettingsChanged?()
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
