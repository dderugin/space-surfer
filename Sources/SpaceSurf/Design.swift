import ScanCore
import SwiftUI

extension FileCategory {
    var title: String {
        switch self {
        case .images: "Images"
        case .video: "Video"
        case .audio: "Audio"
        case .documents: "Documents"
        case .archives: "Archives"
        case .code: "Code"
        case .other: "Other"
        }
    }

    func color(in scheme: ColorScheme) -> Color {
        let color: Color = switch self {
        case .images: Color(red: 0.36, green: 0.75, blue: 0.67)
        case .video: Color(red: 0.66, green: 0.55, blue: 0.86)
        case .audio: Color(red: 0.88, green: 0.55, blue: 0.70)
        case .documents: Color(red: 0.42, green: 0.69, blue: 0.90)
        case .archives: Color(red: 0.93, green: 0.69, blue: 0.36)
        case .code: Color(red: 0.68, green: 0.77, blue: 0.42)
        case .other: Color(red: 0.66, green: 0.69, blue: 0.73)
        }
        return color.opacity(scheme == .dark ? 0.45 : 0.92)
    }
}

@MainActor
enum Design {
    static let accent = Color(red: 0.12, green: 0.43, blue: 0.35)

    static let sizes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.zeroPadsFractionDigits = false
        return formatter
    }()

    static func size(_ bytes: UInt64) -> String {
        sizes.string(fromByteCount: Int64(clamping: bytes))
    }

    static func scanName(_ url: URL) -> String {
        url.path(percentEncoded: false) == "/" ? "Macintosh HD" : url.lastPathComponent
    }
}
