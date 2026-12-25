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
        // .hudWindow 재질은 항상 어둡지만 라벨의 secondaryLabelColor는 effectiveAppearance를 따라
        // 라이트 모드에서 검은 글자가 어두운 HUD에 찍힌다 — 팔레트 전체를 vibrantDark로 고정.
        appearance = NSAppearance(named: .vibrantDark)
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

    /// 커서가 팔레트 근처(마진 24px)에 오면, 커서에서 벗어나는 방향으로 한 틱에 조금씩 이동.
    /// 커서가 팔레트 '위'에 있으면 이동하지 않는다(클릭 방해 금지) — 회피 자체는 캔버스 드래그 중에만
    /// startAvoiding()으로 켜진다. 이동은 편집기 윈도우(작으면 화면) 안으로 클램프된다.
    private func avoidCursorTick() {
        guard isVisible else { return }
        let mouse = NSEvent.mouseLocation
        let frame = self.frame
        // 커서가 팔레트 위에 있으면 도망가지 않는다 — 그대로 두어야 버튼을 누를 수 있다
        if frame.contains(mouse) { return }
        let margin: CGFloat = 24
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
        let step: CGFloat = 8   // 틱당 이동량 — 부드러운 회피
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

    /// Apple 마크업 HUD 관례: 시스템 모드와 무관하게 항상 어두운 반투명 패널
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
        ctx.setFillColor(NSColor(white: 0.09, alpha: 0.96).cgColor)
        ctx.addPath(path.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.14).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path.cgPath)
        ctx.strokePath()
    }
}

/// 캡처 결과 편집기 — 캔버스 + 플로팅 도구 팔레트
public final class EditorWindowController: NSWindowController {

    public let canvas: EditorCanvas
    private let statusBar = NSTextField(labelWithString: "")

    /// 창이 닫혔을 때 호출 — 호출부(AppDelegate 등)가 컨트롤러 참조를 정리할 수 있게 노출
    public var onClose: (() -> Void)?

    private var palette: FloatingPalette?
    private var paletteRoot: NSView?
    private var toolButtons: [ToolButton] = []
    private var slider: NSSlider?
    private var sliderLabel: NSTextField?
    private var swatches: [ColorSwatchButton] = []
    private let undoButton = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "실행 취소")!, target: nil, action: nil)
    private let redoButton = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "다시 실행")!, target: nil, action: nil)
    private let copyButton = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "클립보드 복사")!, target: nil, action: nil)
    private let saveButton = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "이미지 저장")!, target: nil, action: nil)
    private var saveMenu: NSMenu?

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
        // 커서 회피는 캔버스 드래그 중에만 — 상시 가동이면 팔레트 위 클릭까지 방해받는다
        canvas.onDragChange = { [weak self] dragging in
            if dragging { self?.palette?.startAvoiding() } else { self?.palette?.stopAvoiding() }
        }
        win.center()
        palette?.orderFrontRegardless()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 닫기(Esc/⌘W/창 닫기) 시 기본 동작: 클립보드 복사 후 닫기
    public func closeWithCopy() {
        canvas.commitPendingText()   // 편집 중인 텍스트를 복사본에 반영
        if SettingsManager.shared.settings.copyOnClose {
            if let img = canvas.renderFinal() {
                ImageOutput.copyToClipboard(img, pixelScale: canvas.pixelScale)
            }
        }
        window?.close()
    }

    /// 창 닫기 버튼(X)으로 닫을 때도 자동 복사
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitPendingText()   // 편집 중인 텍스트를 복사본에 반영
        if sender === window, SettingsManager.shared.settings.copyOnClose,
           let img = canvas.renderFinal() {
            ImageOutput.copyToClipboard(img, pixelScale: canvas.pixelScale)
        }
        return true
    }

    /// 창이 닫힐 때: 편집 상태 저장 + 팔레트 정리 + onClose 통지(호출부 참조 정리)
    public func windowWillClose(_ notification: Notification) {
        EditorCanvas.lastColorIndex = canvas.colorIndex
        EditorCanvas.lastStrokeWidth = canvas.strokeWidth
        EditorCanvas.lastBlurRadius = canvas.blurRadius
        EditorCanvas.lastPixelateCell = canvas.pixelateCell
        EditorCanvas.lastFontSize = canvas.fontSize
        palette?.stopAvoiding()
        palette?.close()
        palette = nil
        onClose?()
    }

    /// 설정 변경(도구 단축키·편집 기본값 등)을 열려 있는 팔레트/캔버스에 반영
    public func syncSettings() {
        canvas.toolKeyMap = EditorTool.keyMap(from: SettingsManager.shared.settings.editorKeys)
        canvas.applyEditorDefaults(SettingsManager.shared.settings.editorDefaults)
        refreshToolKeyLabels()
        refreshSlider(canvas.tool)
    }

    private func copyToClipboard(showStatus: Bool) {
        canvas.commitPendingText()   // 편집 중인 텍스트를 복사본에 반영
        guard let img = canvas.renderFinal() else { setStatus("렌더링 실패"); return }
        ImageOutput.copyToClipboard(img, pixelScale: canvas.pixelScale)
        if showStatus { setStatus("클립보드에 복사됨 ✓") }
    }

    private static func buildWindow(canvas: EditorCanvas) -> NSWindow {
        let ls = canvas.logicalSize
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = screen.width - 120, maxH = screen.height - 140
        let scale = min(1, maxW / ls.width, maxH / ls.height)
        let frame = NSRect(x: 0, y: 0,
                           width: max(480, ls.width * scale),
                           height: max(320, ls.height * scale))

        let win = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "SnapCap 편집기"
        win.isReleasedWhenClosed = false
        win.backgroundColor = .windowBackgroundColor   // 시스템 창 배경 — 다크/라이트 자동 대응
        win.contentMinSize = NSSize(width: 480, height: 320)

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
        // 2줄 레이아웃: 1줄(도구+선택+undo/redo+복사/저장), 2줄(색상+슬라이더+상태).
        // 이전 1줄 구성은 실제 폭 ~1,030pt로 660pt 팔레트를 초과해 우측 요소(복사/저장)가 클립됐다.
        let spacing: CGFloat = 2          // 도구 간격 2
        let sepBreath: CGFloat = 6        // 그룹 구분선 뒤 호흡
        let insetX: CGFloat = 12          // 내부 패딩 좌우 12
        let insetY: CGFloat = 10          // 내부 패딩 상하 10
        let toolRowH: CGFloat = 36
        let metaRowH: CGFloat = 28
        let rowGap: CGFloat = 4
        var rowWidths: [[CGFloat]] = [[], []]
        var sepCounts: [Int] = [0, 0]
        func add(_ row: NSStackView, _ v: NSView, fixed: CGFloat, isRow1: Bool, isSeparator: Bool = false) {
            row.addArrangedSubview(v)
            if isSeparator {
                row.setCustomSpacing(sepBreath, after: v)
                sepCounts[isRow1 ? 0 : 1] += 1
            }
            rowWidths[isRow1 ? 0 : 1].append(fixed)
        }

        let row1 = NSStackView()
        row1.orientation = .horizontal
        row1.spacing = spacing
        row1.alignment = .centerY
        let row2 = NSStackView()
        row2.orientation = .horizontal
        row2.spacing = spacing
        row2.alignment = .centerY

        let keyMap = SettingsManager.shared.toolKeyReverseMap

        // 1줄: 도구 (모자이크 제외 — 블러는 진짜 부드러운 블러 하나)
        for tool in EditorTool.uiTools where tool != .select {
            let b = ToolButton(tool: tool)
            b.toolTip = tool.keyMapTooltip(SettingsManager.shared.settings.editorKeys[tool.rawValue])
            b.keyLabel = keyMap[tool] ?? ""
            b.target = self
            b.action = #selector(toolTapped(_:))
            b.widthAnchor.constraint(equalToConstant: 32).isActive = true
            b.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
            toolButtons.append(b)
            add(row1, b, fixed: 32, isRow1: true)
        }
        add(row1, makeSeparator(height: 28), fixed: 1, isRow1: true, isSeparator: true)

        // 선택 도구
        let sel = ToolButton(tool: .select)
        sel.toolTip = "선택/이동"
        sel.keyLabel = keyMap[.select] ?? ""
        sel.target = self
        sel.action = #selector(toolTapped(_:))
        sel.widthAnchor.constraint(equalToConstant: 32).isActive = true
        sel.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
        toolButtons.append(sel)
        add(row1, sel, fixed: 32, isRow1: true)
        add(row1, makeSeparator(height: 28), fixed: 1, isRow1: true, isSeparator: true)

        // undo/redo — 도구 셀과 같은 보더리스 아이콘 버튼 (시스템 툴바 톤)
        undoButton.isBordered = false
        undoButton.contentTintColor = NSColor.white.withAlphaComponent(0.6)
        undoButton.toolTip = "실행 취소"
        undoButton.target = self
        undoButton.action = #selector(undoTapped)
        undoButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        undoButton.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
        add(row1, undoButton, fixed: 30, isRow1: true)
        redoButton.isBordered = false
        redoButton.contentTintColor = NSColor.white.withAlphaComponent(0.6)
        redoButton.toolTip = "다시 실행"
        redoButton.target = self
        redoButton.action = #selector(redoTapped)
        redoButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        redoButton.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
        add(row1, redoButton, fixed: 30, isRow1: true)
        add(row1, makeSeparator(height: 28), fixed: 1, isRow1: true, isSeparator: true)

        // 복사 + 저장 (PNG·JPEG를 하나의 저장 버튼 팝업 메뉴로 통합 — 1줄 폭 절약)
        copyButton.isBordered = false
        copyButton.contentTintColor = NSColor.white.withAlphaComponent(0.8)
        copyButton.toolTip = "클립보드로 복사"
        copyButton.target = self
        copyButton.action = #selector(copyTapped)
        copyButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        copyButton.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
        add(row1, copyButton, fixed: 30, isRow1: true)

        let menu = NSMenu()
        let pngItem = NSMenuItem(title: "PNG로 저장", action: #selector(savePngTapped), keyEquivalent: "")
        pngItem.target = self
        menu.addItem(pngItem)
        let jpgItem = NSMenuItem(title: "JPEG로 저장", action: #selector(saveJpgTapped), keyEquivalent: "")
        jpgItem.target = self
        menu.addItem(jpgItem)
        saveMenu = menu
        saveButton.isBordered = false
        saveButton.contentTintColor = NSColor.white.withAlphaComponent(0.8)
        saveButton.toolTip = "이미지로 저장 (PNG/JPEG)"
        saveButton.target = self
        saveButton.action = #selector(saveTapped(_:))
        saveButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        saveButton.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
        add(row1, saveButton, fixed: 30, isRow1: true)

        // 2줄: 색상 스와치 + 컬러웰 + 슬라이더 + 상태 표시
        for c in Self.defaultPalette {
            let sw = ColorSwatchButton(color: c)
            sw.target = self
            sw.action = #selector(colorTapped(_:))
            sw.widthAnchor.constraint(equalToConstant: 20).isActive = true
            sw.heightAnchor.constraint(equalToConstant: 20).isActive = true
            swatches.append(sw)
            add(row2, sw, fixed: 20, isRow1: false)
        }
        let well = NSColorWell()
        if #available(macOS 13.0, *) { well.colorWellStyle = .minimal }   // HUD 톤 정합
        well.target = self
        well.action = #selector(colorWellChanged(_:))
        well.widthAnchor.constraint(equalToConstant: 24).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        add(row2, well, fixed: 24, isRow1: false)
        add(row2, makeSeparator(height: 20), fixed: 1, isRow1: false, isSeparator: true)

        // 폭을 고정 + 등폭 글꼴로 도구 전환 시 라벨 폭 변동(좌우 흔들림) 제거
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = NSColor.white.withAlphaComponent(0.6)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 76).isActive = true
        sliderLabel = label
        add(row2, label, fixed: 76, isRow1: false)
        let sl = NSSlider(value: 3, minValue: 1, maxValue: 40, target: self, action: #selector(sliderChanged(_:)))
        sl.controlSize = .small
        sl.widthAnchor.constraint(equalToConstant: 120).isActive = true
        slider = sl
        add(row2, sl, fixed: 120, isRow1: false)

        statusBar.stringValue = ""
        statusBar.font = NSFont.systemFont(ofSize: 11)
        statusBar.textColor = NSColor.white.withAlphaComponent(0.6)
        statusBar.alignment = .right
        statusBar.lineBreakMode = .byTruncatingTail
        // 남는 폭을 흡수해 자연스럽게 우측 정렬
        statusBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add(row2, statusBar, fixed: 0, isRow1: false)

        // 팔레트 폭 = 내용 합산 + 패딩으로 자동 계산
        func requiredWidth(_ idx: Int) -> CGFloat {
            let fixed = rowWidths[idx].reduce(0, +)
            let n = rowWidths[idx].count
            return insetX * 2 + fixed + spacing * CGFloat(max(0, n - 1)) + sepBreath * CGFloat(sepCounts[idx])
        }
        let paletteSize = NSSize(width: max(requiredWidth(0), requiredWidth(1)).rounded(.up),
                                 height: insetY * 2 + toolRowH + rowGap + metaRowH)

        // 편집기 윈도우 우상단 위쪽에 초기 배치
        var origin = win.frame.origin
        origin.x = win.frame.maxX - paletteSize.width - 24
        origin.y = win.frame.maxY - paletteSize.height - 16
        let vis = NSScreen.main?.visibleFrame ?? win.frame
        origin.x = max(vis.minX + 8, min(origin.x, vis.maxX - paletteSize.width - 8))
        origin.y = max(vis.minY + 8, min(origin.y, vis.maxY - paletteSize.height - 8))

        let p = FloatingPalette(contentRect: NSRect(origin: origin, size: paletteSize))
        let root = PaletteBackgroundView(frame: NSRect(origin: .zero, size: paletteSize))
        p.contentView = root
        paletteRoot = root
        palette = p
        // 커서 회피 이동은 편집기 윈도우 영역 안으로 제한
        p.boundaryProvider = { [weak self] in
            self?.window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        }

        let column = NSStackView(views: [row1, row2])
        column.orientation = .vertical
        column.spacing = rowGap
        column.alignment = .leading
        column.edgeInsets = NSEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            column.topAnchor.constraint(equalTo: root.topAnchor),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            // 2줄을 팔레트 폭까지 늘려 상태 표시가 우측에 안착하게 한다.
            // 상수는 column.edgeInsets의 12와 같아야 한다 — required 핀을 0으로 두면
            // NSStackView의 자체 leading 정렬 제약(999)이 조용히 깨져 좌측 여백이 사라지고
            // 1줄과 2줄의 좌측 기준이 어긋난다.
            row2.leadingAnchor.constraint(equalTo: column.leadingAnchor, constant: insetX),
            row2.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: -insetX),
            // NSStackView는 낮은 hugging으로도 뷰를 늘려주지 않으므로(잔여 폭은 trailing에 그대로 남음)
            // 상태 표시 trailing을 명시 핀해 우측 정렬 + 남는 폭 흡수를 보장한다.
            statusBar.trailingAnchor.constraint(equalTo: row2.trailingAnchor),
        ])
        row1.heightAnchor.constraint(equalToConstant: toolRowH).isActive = true
        row2.heightAnchor.constraint(equalToConstant: metaRowH).isActive = true

        selectTool(canvas.tool)
        refreshSlider(canvas.tool)
        applyPaletteSelection()
    }

    private func makeSeparator(height: CGFloat) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        // 팔레트는 vibrantDark 고정(HUD는 항상 어두움). 동적 separatorColor는 생성 시점의
        // cgColor로 얼어 라이트 모드에서 어두운 색이 되어 어두운 HUD에 안 보인다 — 흰 고정 알파 사용.
        v.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        v.layer?.cornerRadius = 0.5
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    /// 초기 팔레트 상태를 캔버스의 복원된 상태에 맞춘다
    private func applyPaletteSelection() {
        if canvas.colorIndex >= 0 && canvas.colorIndex < swatches.count {
            swatches[canvas.colorIndex].isSelected = true
            swatches[canvas.colorIndex].needsDisplay = true
        }
        for b in toolButtons {
            b.activeBackground = b.tool == canvas.tool ? NSColor.controlAccentColor : nil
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
            b.activeBackground = b.tool == tool ? NSColor.controlAccentColor : nil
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
            // 설정창과 IntensityRange 상수 공유 — 저장된 기본값(예: blurRadius 45)이
            // 팔레트 슬라이더 범위 밖에 놓이는 불일치 제거
            value = Double(canvas.pixelateCell); range = IntensityRange.cell
        } else if tool == .blurGaussian {
            value = Double(canvas.blurRadius); range = IntensityRange.blur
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
        // 보더리스 아이콘 버튼 — 비활성 상태를 시스템 툴바처럼 흐리게
        undoButton.contentTintColor = canvas.canUndo ? NSColor.white.withAlphaComponent(0.6) : NSColor.white.withAlphaComponent(0.2)
        redoButton.contentTintColor = canvas.canRedo ? NSColor.white.withAlphaComponent(0.6) : NSColor.white.withAlphaComponent(0.2)
    }

    @objc private func copyTapped() {
        copyToClipboard(showStatus: true)
    }

    /// 저장 버튼 — 버튼 아래에 PNG/JPEG 메뉴를 띄운다
    @objc private func saveTapped(_ sender: NSButton) {
        guard let menu = saveMenu else { return }
        let origin = sender.convert(NSPoint(x: sender.bounds.minX, y: sender.bounds.maxY + 4), to: nil)
        menu.popUp(positioning: nil, at: origin, in: sender.window?.contentView)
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

/// 도구 셀 — Screenshot.app 마크업 툴바 항목 톤.
/// 32×36 셀: 아이콘 15pt(medium) 중앙 상단, 키 글자 8pt monospaced 하단.
/// 선택 배경은 controlAccentColor 알파 1.0 라운드 8 (시스템 segmented 선택과 동일한 느낌).
final class ToolButton: NSButton {
    let tool: EditorTool
    var keyLabel = "" { didSet { needsDisplay = true } }
    /// 선택 상태 배경 (selectTool에서 설정)
    var activeBackground: NSColor? { didSet { needsDisplay = true } }

    private let baseIcon: NSImage?
    private var pressed = false
    private var tintedIcon: NSImage?
    private var tintedFor: NSColor?

    init(tool: EditorTool) {
        self.tool = tool
        baseIcon = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        super.init(frame: .zero)
        isBordered = false
        setAccessibilityLabel(tool.label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        needsDisplay = true
        super.mouseDown(with: event)   // 시스템 트래킹 — 마우스 업에서 액션
        pressed = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cell = bounds.insetBy(dx: 2, dy: 2)
        let shape = NSBezierPath(roundedRect: cell, xRadius: 8, yRadius: 8).cgPath
        if activeBackground != nil {
            ctx.setFillColor(NSColor.controlAccentColor.cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
        } else if pressed {
            // 눌림 반응 — 시스템 툴바 항목 수준의 옅은 하이라이트
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
        }

        // 아이콘 — 중앙 상단 (상단에서 6..21 영역)
        if let base = baseIcon {
            let tint = activeBackground != nil ? NSColor.white : NSColor.white.withAlphaComponent(0.55)
            let icon = tinted(tint, from: base)
            let rect = CGRect(x: bounds.midX - icon.size.width / 2,
                              y: bounds.height - 21 + (15 - icon.size.height) / 2,
                              width: icon.size.width, height: icon.size.height)
            icon.draw(in: rect)
        }

        // 키 글자 — 하단 (아래에서 2..10 영역)
        guard !keyLabel.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(activeBackground != nil ? 0.95 : 0.5),
        ]
        let s = keyLabel.uppercased() as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.minY + 2), withAttributes: attrs)
    }

    private func tinted(_ tint: NSColor, from base: NSImage) -> NSImage {
        if let cached = tintedIcon, let forTint = tintedFor, forTint == tint { return cached }
        let img = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tintedIcon = img
        tintedFor = tint
        return img
    }
}

/// 색상 스와치 — 20×20 원형. 선택 시 흰 1pt 간격을 두고 accent 2pt 링.
/// 흰색 스와치는 어두운 HUD에서도 보이도록 어두운 테두리 필수.
final class ColorSwatchButton: NSButton {
    let color: NSColor
    var isSelected = false { didSet { needsDisplay = true } }

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        isBordered = false
        setAccessibilityLabel("색상")
    }
    required init?(coder: NSCoder) { fatalError() }

    private var isLightSwatch: Bool {
        guard let c = color.usingColorSpace(.sRGB) else { return false }
        return c.redComponent > 0.92 && c.greenComponent > 0.92 && c.blueComponent > 0.92
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let mainR: CGFloat = 7   // 주 원 지름 14
        let mainRect = CGRect(x: c.x - mainR, y: c.y - mainR, width: mainR * 2, height: mainR * 2)

        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: mainRect)
        ctx.setStrokeColor(isLightSwatch ? NSColor(white: 0, alpha: 0.25).cgColor
                                         : NSColor(white: 1, alpha: 0.25).cgColor)
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: mainRect.insetBy(dx: 0.5, dy: 0.5))

        if isSelected {
            // 흰 간격 1pt (반지름 7..8) + accent 링 2pt (반지름 8..10)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: CGRect(x: c.x - 7.5, y: c.y - 7.5, width: 15, height: 15))
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18))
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

/// SF 심볼을 지정 색으로 틴트한 이미지 — 커스텀 draw에서 시스템 아이콘을 쓰기 위한 공용 헬퍼.
func tintedSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium,
                  tint: NSColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) else { return nil }
    return NSImage(size: base.size, flipped: false) { rect in
        base.draw(in: rect)
        tint.set()
        rect.fill(using: .sourceAtop)
        return true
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
