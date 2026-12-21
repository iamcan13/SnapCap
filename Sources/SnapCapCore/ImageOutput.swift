import AppKit

public enum ImageFormat: String {
    case png
    case jpeg
}

/// 이미지 저장 / 클립보드 복사 유틸
public enum ImageOutput {

    public static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    public static func jpegData(_ image: CGImage, quality: CGFloat = 0.9) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    public static func data(_ image: CGImage, format: ImageFormat) -> Data? {
        format == .png ? pngData(image) : jpegData(image)
    }

    /// 이미지를 지정 경로에 저장. 확장자가 .jpg/.jpeg면 JPEG, 아니면 PNG.
    public static func save(_ image: CGImage, to url: URL, format: ImageFormat? = nil) throws {
        let fmt: ImageFormat
        if let format {
            fmt = format
        } else {
            let ext = url.pathExtension.lowercased()
            fmt = (ext == "jpg" || ext == "jpeg") ? .jpeg : .png
        }
        guard let data = data(image, format: fmt) else {
            throw NSError(domain: "SnapCap", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "이미지 데이터 생성 실패"])
        }
        try data.write(to: url)
    }

    /// 클립보드에 이미지 복사 (PNG 데이터 + NSImage)
    /// - Parameter pixelScale: Retina 캡처(2x)는 `2`를 넣어 논리 크기 NSImage를 만든다.
    ///   지정하지 않으면 픽셀 크기가 그대로 72dpi 크기로 취급돼 Slack/문서에 두 배로 붙는다.
    public static func copyToClipboard(_ image: CGImage, pixelScale: CGFloat = 1) {
        let scale = max(1, pixelScale)
        let pb = NSPasteboard.general
        pb.clearContents()
        let ns = NSImage(cgImage: image,
                         size: NSSize(width: CGFloat(image.width) / scale,
                                      height: CGFloat(image.height) / scale))
        pb.writeObjects([ns])
        if let data = pngData(image) { pb.setData(data, forType: .png) }
    }

    /// 기본 저장 경로: ~/Downloads/SnapCap-20261222-153045.png
    public static func defaultOutputURL(format: ImageFormat = .png) -> URL {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let ext = format == .png ? "png" : "jpg"
        return dir.appendingPathComponent("SnapCap-\(f.string(from: Date())).\(ext)")
    }
}
