import SwiftUI

/// Подсказки списка источников - одни на поповер и панель окна «Комната»: тот же текст и та же раскладка.
/// Значок - в колонке иконок приложений (`Metrics.iconSize`), текст - с края имён приложений.
/// Sidebar-список ограничивает текст строки одной линией - отсюда явный `lineLimit` и `fixedSize`.
struct NoSourcesHint: View {
    var body: some View {
        SourcesHint(systemImage: "speaker.slash", text: "Нет источников звука. Приложения появятся здесь, когда начнут играть.")
    }
}

struct HeadphonesOnlyHint: View {
    var body: some View {
        // Коротко, в одну строку: длинный текст система переносила со знаком дефиса («науш-никах»).
        SourcesHint(systemImage: "headphones", text: "Без наушников - только стерео")
    }
}

private struct SourcesHint: View {
    let systemImage: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: systemImage)
                .frame(width: Metrics.iconSize)
            Text(text)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
