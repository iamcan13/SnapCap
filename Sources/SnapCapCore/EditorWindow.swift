import AppKit

/// 편집기 도구 팔레트 — 윈도우에 도킹하지 않는 플로팅 패널.
/// 마우스 커서가 다가오면 부드럽게 피해 가되, 편집기 윈도우 영역 안에서만 이동한다.
final class FloatingPalette: NSPanel {

    private var avoidTimer: Timer?
    /// 회피 이동을 제한할 영역 (보통 편집기 윈도우 frame)
    var boundaryProvider: (() -> NSRect)?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = true   // 배경 드래그로 위치 조정 가능
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    func startAvoiding() {
        guard avoidTimer == nil else { return }
        avoidTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.avoidCursorTick()
        }
    }

    func stopAvoiding() {
        avoidTimer?.invalidate()
        avoidTimer = nil
    }

    /// 커서가 팔레트 근처(마진 48px)에 오면, 커서에서 벗어나는 방향으로 한 틱에 조금씩 이동.
    /// 이동은 편집기 윈도우(작으면 화면) 안으로 클램프된다.
    private func avoidCursorTick() {
        guard isVisible else { return }
        let mouse = NSEvent.mouseLocation
        let frame = self.frame
        let margin: CGFloat = 48
        let expanded = frame.insetBy(dx: -margin, dy: -margin)
        guard expanded.contains(mouse) else { return }

        let vis = NSScreen.screens.first(where: { $0.visibleFrame.contains(mouse) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? frame
        var bounds = boundaryProvider?() ?? vis
        // 팔레트가 편집창보다 크면 편집창 안에 못 들어가므로 화면으로 폴백
        if bounds.width < frame.width + 16 || bounds.height < frame.height + 16 { bounds = vis }

        var dx = frame.midX - mouse.x
        var dy = frame.midY - mouse.y
        let len = max(1, hypot(dx, dy))
        dx /= len
        dy /= len
        let step: CGFloat = 14   // 틱당 이동량 — 부드러운 회피
        var origin = frame.origin
        origin.x += dx * step
        origin.y += dy * step
        origin.x = max(bounds.minX + 8, min(origin.x, bounds.maxX - frame.width - 8))
        origin.y = max(bounds.minY + 8, min(origin.y, bounds.maxY - frame.height - 8))
        setFrameOrigin(origin)
    }
}

/// 팔레트 배경 — HUD 느낌의 라운드 반투명 패널
final class PaletteBackgroundView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    private let effect: NSVisualEffectView

    init() {
        effect = NSVisualEffectView()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effect)
        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// 캡처 결과 편집기 — 캔버스 + 플로팅 도구 팔레트
public final class EditorWindowController: NSWindowController {

    public let canvas: EditorCanvas
    private let statusBar = NSTextField(labelWithString: "")

    private var palette: FloatingPalette?
    private var paletteRoot: NSView?
    private var toolButtons: [ToolButton] = []
    private var slider: NSSlider?
    private var sliderLabel: NSTextField?
    private var swatches: [ColorSwatchButton] = []
    private let undoButton = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "실행 취소")!, target: nil, action: nil)
    private let redoButton = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "다시 실행")!, target: nil, action: nil)
    private let copyButton = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "클립보드 복사")!, target: nil, action: nil)
    private let savePngButton = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "PNG 저장")!, target: nil, action: nil)
    private let saveJpgButton = NSButton(image: NSImage(systemSymbolName: "photo", accessibilityDescription: "JPEG 저장")!, target: nil, action: nil)

    public static let defaultPalette: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen,
        .systemBlue, .systemPurple, .black, .white,
    ]

    public init(image: CGImage, pixelScale: CGFloat) {
        canvas = EditorCanvas(image: image, pixelScale: pixelScale)
        let win = Self.buildWindow(canvas: canvas)
        super.init(window: win)
        buildPalette(for: win)
        canvas.onStateChange = { [weak self] in self?.refreshButtons() }
        canvas.onToolChange = { [weak self] tool in self?.refreshSlider(tool) }
        canvas.onCloseRequested = { [weak self] in self?.closeWithCopy() }
        canvas.onCopyRequested = { [weak self] in self?.copyToClipboard(showStatus: true) }
        win.center()
        palette?.orderFrontRegardless()
        palette?.startAvoiding()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 닫기(Esc/⌘W/창 닫기) 시 기본 동작: 클립보드 복사 후 닫기
    public func closeWithCopy() {
        if SettingsManager.shared.settings.copyOnClose {
            if let img = canvas.renderFinal() {
                ImageOutput.copyToClipboard(img)
            }
        }
        window?.close()
    }

    /// 창 닫기 버튼(X)으로 닫을 때도 자동 복사
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window, SettingsManager.shared.settings.copyOnClose,
           let img = canvas.renderFinal() {
            ImageOutput.copyToClipboard(img)
        }
        return true
    }

    /// 창이 닫힐 때: 편집 상태 저장 + 팔레트 정리
    public func windowWillClose(_ notification: Notification) {
        EditorCanvas.lastColorIndex = canvas.colorIndex
        EditorCanvas.lastStrokeWidth = canvas.strokeWidth
        EditorCanvas.lastBlurRadius = canvas.blurRadius
        EditorCanvas.lastPixelateCell = canvas.pixelateCell
        EditorCanvas.lastFontSize = canvas.fontSize
        palette?.stopAvoiding()
        palette?.close()
        palette = nil
    }

    /// 설정 변경(도구 단축키 등)을 열려 있는 팔레트/캔버스에 반영
    public func syncSettings() {
        canvas.toolKeyMap = EditorTool.keyMap(from: SettingsManager.shared.settings.editorKeys)
        refreshToolKeyLabels()
    }

    private func copyToClipboard(showStatus: Bool) {
        guard let img = canvas.renderFinal() else { setStatus("렌더링 실패"); return }
        ImageOutput.copyToClipboard(img)
        if showStatus { setStatus("클립보드에 복사됨 ✓") }
    }

    private static func buildWindow(canvas: EditorCanvas) -> NSWindow {
        let ls = canvas.logicalSize
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = screen.width - 120, maxH = screen.height - 140
        let scale = min(1, maxW / ls.width, maxH / ls.height)
        let frame = NSRect(x: 0, y: 0,
                           width: max(420, ls.width * scale),
                           height: max(320, ls.height * scale))

        let win = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "SnapCap 편집기"
        win.isReleasedWhenClosed = false

        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        win.contentView = content

        content.addSubview(canvas)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        return win
    }

    // MARK: - 플로팅 팔레트

    private func buildPalette(for win: NSWindow) {
        let paletteSize = NSSize(width: 660, height: 108)
        // 편집기 윈도우 우상단 위쪽에 초기 배치
        var origin = win.frame.origin
        origin.x = win.frame.maxX - paletteSize.width - 24
        origin.y = win.frame.maxY - paletteSize.height - 16
        let vis = NSScreen.main?.visibleFrame ?? win.frame
        origin.x = max(vis.minX + 8, min(origin.x, vis.maxX - paletteSize.width - 8))
        origin.y = max(vis.minY + 8, min(origin.y, vis.maxY - paletteSize.height - 8))

        let p = FloatingPalette(contentRect: NSRect(origin: origin, size: paletteSize))
        let root = PaletteBackgroundView()
        root.frame = NSRect(origin: .zero, size: paletteSize)
        p.contentView = root
        paletteRoot = root
        palette = p
        // 커서 회피 이동은 편집기 윈도우 영역 안으로 제한
        p.boundaryProvider = { [weak self] in
            self?.window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        }

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 10, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let keyMap = SettingsManager.shared.toolKeyReverseMap

        // 1줄: 도구 (모자이크 제외 — 블러는 진짜 부드러운 블러 하나)
        for tool in EditorTool.uiTools where tool != .select {
            let b = ToolButton(tool: tool)
            b.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label)
            b.contentTintColor = NSColor.white
            b.imagePosition = .imageOnly
            b.toolTip = tool.keyMapTooltip(SettingsManager.shared.settings.editorKeys[tool.rawValue])
            b.keyLabel = keyMap[tool] ?? ""
            b.target = self
            b.action = #selector(toolTapped(_:))
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            b.heightAnchor.constraint(equalToConstant: 40).isActive = true
            toolButtons.append(b)
            stack.addArrangedSubview(b)
        }
        stack.addArrangedSubview(makeSeparator())

        // 2줄: 선택 도구 + 색상 + 굵기 + undo/redo + 내보내기
        let sel = ToolButton(tool: .select)
        sel.image = NSImage(systemSymbolName: EditorTool.select.symbol, accessibilityDescription: "선택")
        sel.contentTintColor = NSColor.white
        sel.imagePosition = .imageOnly
        sel.toolTip = "선택/이동"
        sel.keyLabel = keyMap[.select] ?? ""
        sel.target = self
        sel.action = #selector(toolTapped(_:))
        sel.widthAnchor.constraint(equalToConstant: 34).isActive = true
        sel.heightAnchor.constraint(equalToConstant: 40).isActive = true
        toolButtons.append(sel)
        stack.addArrangedSubview(sel)
        stack.addArrangedSubview(makeSeparator())

        for c in Self.defaultPalette {
            let sw = ColorSwatchButton(color: c)
            sw.target = self
            sw.action = #selector(colorTapped(_:))
            sw.widthAnchor.constraint(equalToConstant: 18).isActive = true
            sw.heightAnchor.constraint(equalToConstant: 18).isActive = true
            swatches.append(sw)
            stack.addArrangedSubview(sw)
        }
        let well = NSColorWell()
        well.target = self
        well.action = #selector(colorWellChanged(_:))
        well.widthAnchor.constraint(equalToConstant: 30).isActive = true
        well.heightAnchor.constraint(equalToConstant: 22).isActive = true
        stack.addArrangedSubview(well)
        stack.addArrangedSubview(makeSeparator())

        let label = NSTextField(labelWithString: "선 굵기")
        label.font = NSFont.systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        sliderLabel = label
        stack.addArrangedSubview(label)
        let sl = NSSlider(value: 3, minValue: 1, maxValue: 40, target: self, action: #selector(sliderChanged(_:)))
        sl.controlSize = .small
        sl.widthAnchor.constraint(equalToConstant: 110).isActive = true
        slider = sl
        stack.addArrangedSubview(sl)
        stack.addArrangedSubview(makeSeparator())

        undoButton.bezelStyle = .shadowlessSquare
        undoButton.contentTintColor = NSColor.white
        undoButton.imagePosition = .imageOnly
        undoButton.target = self
        undoButton.action = #selector(undoTapped)
        redoButton.bezelStyle = .shadowlessSquare
        redoButton.contentTintColor = NSColor.white
        redoButton.imagePosition = .imageOnly
        redoButton.target = self
        redoButton.action = #selector(redoTapped)
        stack.addArrangedSubview(undoButton)
        stack.addArrangedSubview(redoButton)
        stack.addArrangedSubview(makeSeparator())

        copyButton.bezelStyle = .shadowlessSquare
        copyButton.contentTintColor = NSColor.white
        copyButton.imagePosition = .imageOnly
        copyButton.toolTip = "클립보드로 복사"
        copyButton.target = self
        copyButton.action = #selector(copyTapped)
        savePngButton.bezelStyle = .shadowlessSquare
        savePngButton.contentTintColor = NSColor.white
        savePngButton.imagePosition = .imageOnly
        savePngButton.toolTip = "PNG로 저장"
        savePngButton.target = self
        savePngButton.action = #selector(savePngTapped)
        saveJpgButton.bezelStyle = .shadowlessSquare
        saveJpgButton.contentTintColor = NSColor.white
        saveJpgButton.imagePosition = .imageOnly
        saveJpgButton.toolTip = "JPEG로 저장"
        saveJpgButton.target = self
        saveJpgButton.action = #selector(saveJpgTapped)
        stack.addArrangedSubview(copyButton)
        stack.addArrangedSubview(savePngButton)
        stack.addArrangedSubview(saveJpgButton)

        statusBar.stringValue = ""
        statusBar.font = NSFont.systemFont(ofSize: 10)
        statusBar.textColor = .secondaryLabelColor
        stack.addArrangedSubview(statusBar)

        selectTool(canvas.tool)
        refreshSlider(canvas.tool)
        applyPaletteSelection()
    }

    private func makeSeparator() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        v.layer?.cornerRadius = 0.5
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return v
    }

    /// 초기 팔레트 상태를 캔버스의 복원된 상태에 맞춘다
    private func applyPaletteSelection() {
        if canvas.colorIndex >= 0 && canvas.colorIndex < swatches.count {
            swatches[canvas.colorIndex].isSelected = true
            swatches[canvas.colorIndex].needsDisplay = true
        }
        for b in toolButtons {
            let active = b.tool == canvas.tool
            b.activeBackground = active ? NSColor.controlAccentColor.withAlphaComponent(0.35) : nil
            b.contentTintColor = active ? NSColor.white : NSColor.white.withAlphaComponent(0.72)
        }
        refreshSlider(canvas.tool)
        refreshButtons()
    }

    // MARK: - 액션

    @objc private func toolTapped(_ sender: ToolButton) {
        selectTool(sender.tool)
    }

    private func selectTool(_ tool: EditorTool) {
        canvas.tool = tool
        for b in toolButtons {
            let active = b.tool == tool
            b.activeBackground = active ? NSColor.controlAccentColor.withAlphaComponent(0.35) : nil
            b.contentTintColor = active ? NSColor.white : NSColor.white.withAlphaComponent(0.72)
        }
    }

    @objc private func colorTapped(_ sender: ColorSwatchButton) {
        canvas.color = sender.color
        canvas.colorIndex = swatches.firstIndex(where: { $0 === sender }) ?? -1
        EditorCanvas.lastColorIndex = canvas.colorIndex
        for s in swatches { s.isSelected = false; s.needsDisplay = true }
        sender.isSelected = true
        sender.needsDisplay = true
    }

    @objc private func colorWellChanged(_ sender: NSColorWell) {
        canvas.color = sender.color
        canvas.colorIndex = -1
        for s in swatches { s.isSelected = false; s.needsDisplay = true }
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let v = sender.doubleValue
        let tool = canvas.tool
        canvas.intensity = Int(v)
        sliderLabel?.stringValue = "\(tool.sliderLabel) \(Int(v))"
    }

    private func refreshSlider(_ tool: EditorTool) {
        let value: Double
        let range: ClosedRange<Double>
        if tool == .blurPixel {
            value = Double(canvas.pixelateCell); range = 3...40
        } else if tool == .blurGaussian {
            value = Double(canvas.blurRadius); range = 4...40
        } else if tool == .text || tool == .bubble || tool == .number {
            value = Double(canvas.fontSize); range = 10...48
        } else {
            value = Double(canvas.strokeWidth); range = 1...16
        }
        slider?.minValue = range.lowerBound
        slider?.maxValue = range.upperBound
        slider?.doubleValue = value
        sliderLabel?.stringValue = "\(tool.sliderLabel) \(Int(value))"
    }

    /// 설정에서 도구 단축키가 바뀌면 팔레트 라벨도 갱신
    public func refreshToolKeyLabels() {
        let keyMap = SettingsManager.shared.toolKeyReverseMap
        for b in toolButtons {
            b.keyLabel = keyMap[b.tool] ?? ""
            b.toolTip = b.tool.keyMapTooltip(SettingsManager.shared.settings.editorKeys[b.tool.rawValue])
            b.needsDisplay = true
        }
    }

    @objc private func undoTapped() { canvas.undo(); refreshButtons() }
    @objc private func redoTapped() { canvas.redo(); refreshButtons() }

    private func refreshButtons() {
        undoButton.isEnabled = canvas.canUndo
        redoButton.isEnabled = canvas.canRedo
    }

    @objc private func copyTapped() {
        copyToClipboard(showStatus: true)
    }

    @objc private func savePngTapped() { save(format: .png) }
    @objc private func saveJpgTapped() { save(format: .jpeg) }

    private func save(format: ImageFormat) {
        guard let img = canvas.renderFinal() else { setStatus("렌더링 실패"); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .png ? .png : .jpeg]
        panel.nameFieldStringValue = "SnapCap-\(Int(Date().timeIntervalSince1970)).\(format == .png ? "png" : "jpg")"
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try ImageOutput.save(img, to: url, format: format)
                self?.setStatus("저장됨: \(url.lastPathComponent) ✓")
            } catch {
                self?.setStatus("저장 실패: \(error.localizedDescription)")
            }
        }
    }

    private func setStatus(_ s: String) {
        statusBar.stringValue = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.statusBar.stringValue == s { self?.statusBar.stringValue = "" }
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>, fallback: Double) -> Double {
        range.contains(self) ? self : fallback
    }
}

// MARK: - 헬퍼 뷰들

final class ToolButton: NSButton {
    let tool: EditorTool
    var keyLabel = "" { didSet { needsDisplay = true } }
    /// 선택 상태 배경 (selectTool에서 설정)
    var activeBackground: NSColor? { didSet { needsDisplay = true } }

    init(tool: EditorTool) {
        self.tool = tool
        super.init(frame: .zero)
        isBordered = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 선택 배경 (라운드)
        if let bg = activeBackground {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 8, yRadius: 8)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
        }
        super.draw(dirtyRect)   // 아이콘 (contentTintColor 적용)

        // 아이콘 아래 단축키 글자
        guard !keyLabel.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(activeBackground != nil ? 0.95 : 0.45),
        ]
        let s = keyLabel.uppercased() as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.minY + 3), withAttributes: attrs)
    }
}

final class ColorSwatchButton: NSButton {
    let color: NSColor
    var isSelected = false

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        isBordered = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let inset: CGFloat = 2
        let r = CGRect(x: inset, y: inset, width: bounds.width - inset * 2, height: bounds.height - inset * 2)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: r)
        ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: r.insetBy(dx: 0.5, dy: 0.5))
        if isSelected {
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: r.insetBy(dx: -2, dy: -2))
        }
    }
}

extension EditorTool {
    /// 툴팁에 단축키 표시
    func keyMapTooltip(_ key: String?) -> String {
        if let key, !key.isEmpty {
            return "\(label) (\(key.uppercased()))"
        }
        return "\(label) (단축키 해제됨)"
    }
}

extension NSColor {
    /// "#RRGGBB" → NSColor
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X",
                      Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
