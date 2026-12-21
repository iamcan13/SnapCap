import AppKit
import Carbon.HIToolbox

/// 글로벌 캡처 단축키 바인딩
public struct HotKeyBinding: Codable, Equatable {
    public var keyCode: Int
    /// Carbon modifier 조합 (cmdKey|optionKey …)
    public var modifiers: Int

    public init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var display: String {
        // keyCode 0 + 무모디파이어만이 '해제'. ⌘A(keyCode 0, modifiers 768) 같은 합법 바인딩은 정상 표시
        if keyCode == 0 && modifiers == 0 { return "(해제)" }
        return HotKeyUtil.displayString(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers))
    }
    /// 등록 가능한 바인딩인지 (해제 상태가 아닌지)
    public var isActive: Bool { keyCode != 0 || modifiers != 0 }
}

/// 에디터 기본값 + 단축키 설정
public struct SnapCapSettings: Codable, Equatable {
    public var globalHotKeys: [String: HotKeyBinding]     // "full"|"region"|"window"|"scroll"|"editLast"
    public var editorKeys: [String: String]               // EditorTool rawValue → 키 글자
    public var editorDefaults: EditorDefaults
    public var copyOnClose: Bool

    public struct EditorDefaults: Codable, Equatable {
        public var tool: String        // EditorTool rawValue
        public var colorIndex: Int     // 팔레트 인덱스 (0..7), 8 = 커스텀
        public var customColor: String // "#RRGGBB"
        public var strokeWidth: Double
        public var fontSize: Double
        public var blurRadius: Int     // 가우시안 블러 반경 기본값
        public var pixelateCell: Int   // 모자이크 셀 크기 기본값

        public init(tool: String = "arrow", colorIndex: Int = 0, customColor: String = "#7C3AED",
                    strokeWidth: Double = 3, fontSize: Double = 18,
                    blurRadius: Int = 12, pixelateCell: Int = 9) {
            self.tool = tool
            self.colorIndex = colorIndex
            self.customColor = customColor
            self.strokeWidth = strokeWidth
            self.fontSize = fontSize
            self.blurRadius = blurRadius
            self.pixelateCell = pixelateCell
        }
    }

    public static func `default`() -> SnapCapSettings {
        let mods = Int(cmdKey) | Int(optionKey)
        return SnapCapSettings(
            globalHotKeys: [
                "full": HotKeyBinding(keyCode: kVK_ANSI_3, modifiers: mods),
                "region": HotKeyBinding(keyCode: kVK_ANSI_4, modifiers: mods),
                "window": HotKeyBinding(keyCode: kVK_ANSI_5, modifiers: mods),
                "scroll": HotKeyBinding(keyCode: kVK_ANSI_6, modifiers: mods),
                "editLast": HotKeyBinding(keyCode: kVK_ANSI_E, modifiers: mods),
            ],
            editorKeys: EditorTool.defaultKeyMap,
            editorDefaults: EditorDefaults(),
            copyOnClose: true
        )
    }
}

extension EditorTool {
    /// 도구 전환 기본 키 (한 손 왼쪽 위주) — 모자이크(blurPixel)는 UI에서 뺐으므로 매핑도 없다
    public static var defaultKeyMap: [String: String] {
        [
            EditorTool.select.rawValue: "v",
            EditorTool.arrow.rawValue: "a",
            EditorTool.line.rawValue: "l",
            EditorTool.rect.rawValue: "r",
            EditorTool.ellipse.rawValue: "o",
            EditorTool.text.rawValue: "t",
            EditorTool.bubble.rawValue: "s",
            EditorTool.brush.rawValue: "b",
            EditorTool.marker.rawValue: "m",
            EditorTool.blurGaussian.rawValue: "g",
            EditorTool.blurSolid.rawValue: "x",
            EditorTool.number.rawValue: "n",
        ]
    }

    public static func keyMap(from dict: [String: String]) -> [String: EditorTool] {
        var result: [String: EditorTool] = [:]
        for (k, v) in dict {
            // UI에 없는 도구(blurPixel 등 오염된 settings.json 분)까지 걸러 없는 도구가
            // 단축키로 선택돼 슬라이더만 바뀌는 미스매치를 막는다
            guard let t = EditorTool(rawValue: k), EditorTool.uiTools.contains(t), !v.isEmpty else { continue }
            result[v.lowercased()] = t
        }
        return result
    }
}

/// 설정 파일 관리 — ~/Library/Application Support/SnapCap/settings.json
public final class SettingsManager {

    public static let shared = SettingsManager()

    public private(set) var settings: SnapCapSettings

    private var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SnapCap", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("settings.json")
    }

    private init() {
        settings = Self.load(from: Self.defaultURL()) ?? .default()
    }

    static func defaultURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SnapCap", isDirectory: true)
        return dir.appendingPathComponent("settings.json")
    }

    private static func load(from url: URL) -> SnapCapSettings? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(SnapCapSettings.self, from: data)
        } catch {
            // 스키마 불일치/손상 — 조용히 기본값으로 덮어쓰면 사용자 설정(단축키·기본값)이
            // 흔적 없이 사라지므로, 원본을 .bak으로 보존한 뒤 기본값을 쓴다.
            let bak = url.deletingPathExtension().appendingPathExtension("json.bak")
            try? FileManager.default.removeItem(at: bak)
            try? FileManager.default.copyItem(at: url, to: bak)
            NSLog("SnapCap: settings.json 해석 실패 (\(error.localizedDescription)) — \(bak.path)로 백업 후 기본값 사용")
            return nil
        }
    }

    /// 디스크 쓰기 없이 메모리만 갱신 — 슬라이더 드래그 중 틱마다 저장하지 않기 위함
    public func updateInMemory(_ newSettings: SnapCapSettings) {
        settings = newSettings
    }

    public func update(_ newSettings: SnapCapSettings) {
        settings = newSettings
        save()
    }

    public func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(settings) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func resetToDefaults() {
        update(.default())
    }

    // MARK: 편의 접근

    public var toolKeyMap: [String: EditorTool] {
        EditorTool.keyMap(from: settings.editorKeys)
    }

    /// 도구 → 키 글자 (툴바 표시용, 해제된 도구는 없음)
    public var toolKeyReverseMap: [EditorTool: String] {
        var m: [EditorTool: String] = [:]
        for (key, tool) in EditorTool.keyMap(from: settings.editorKeys) { m[tool] = key }
        return m
    }

    public func hotKey(_ id: String) -> HotKeyBinding {
        settings.globalHotKeys[id] ?? SnapCapSettings.default().globalHotKeys[id] ?? HotKeyBinding(keyCode: 0, modifiers: 0)
    }
}
