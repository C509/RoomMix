import AppKit
import SwiftUI

/// Строка источника: иконка + имя. Слайдеры появятся на этапе 2.
struct AppRowView: View {
    let source: AudioSource

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIconCache.shared.icon(for: source))
                .resizable()
                .frame(width: 20, height: 20)
            Text(source.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// `NSWorkspace.icon(forFile:)` недешёвый - кэшируем по bundle ID.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private var cache: [String: NSImage] = [:]

    func icon(for source: AudioSource) -> NSImage {
        if let cached = cache[source.id] { return cached }
        let icon: NSImage
        if let path = source.bundlePath {
            icon = NSWorkspace.shared.icon(forFile: path)
        } else {
            icon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        cache[source.id] = icon
        return icon
    }
}
