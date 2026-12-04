import AppKit
import SwiftUI

/// Вид сверху: мягкая сетка расстояний 1/2/4/8 м, слушатель в центре (вверх - экран), источники-иконки.
/// Подписи колец уходят с диагонали, которую закрыла иконка (`RoomGeometry.ringLabelCenter`).
/// Плавающие подсказки над планом - стеклянные капсулы (системный паттерн macOS 27 для контролов над контентом).
/// Колесо мыши меняет высоту источника под курсором, а над пустым местом плана - выделенного.
/// Строку из боковой панели можно отпустить на плане - источник встанет в эту точку.
struct RoomCanvas: View {
    let store: AppAudioStore
    /// Выделенный источник (bundle ID), общий с микшером и инспектором.
    let selectedID: String?
    let onSelect: (String) -> Void
    /// Отпустили строку панели (bundle ID) в точке плана; `false` - не наш источник.
    let onDrop: (String, RoomPosition) -> Bool

    @State private var hoveredID: String?
    /// Курсор над планом: только тогда колесо без иконки под курсором достаётся выделенному источнику
    /// (монитор событий общий на окно - прокрутка списка микшера не должна менять высоту).
    @State private var isPointerInside = false
    @State private var scrollMonitor: Any?
    /// Накопитель для трекпада: он шлёт много мелких дельт.
    @State private var scrollAccumulator: CGFloat = 0
    /// Над планом тащат строку - кольца подсвечиваются.
    @State private var isDropTargeted = false

    static let coordinateSpace = "room"
    /// Отступ от края плана до внешнего кольца: иконка на 8 м (36 pt, на максимальной высоте ×1,2,
    /// с рамкой выделения) не обрезается. Больше не нужно - круг комнаты должен занимать почти весь план.
    private static let margin: CGFloat = 26
    /// Сколько точек прокрутки трекпада = один шаг высоты.
    private static let preciseScrollStep: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2 - Self.margin

            ZStack {
                // Сетка зависит только от размера и подсветки - не перерисовывается при движении иконок.
                Canvas { context, _ in drawGrid(in: &context, center: center, outer: outer, highlighted: isDropTargeted) }
                    .accessibilityHidden(true)

                ringLabels(center: center, outer: outer)

                Label("Экран", systemImage: "display")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .position(x: center.x, y: max(8, center.y - outer - 14))
                    .accessibilityHidden(true)

                ListenerView(store: store)
                    .position(center)

                ForEach(store.roomSources) { source in
                    if let channel = store.channel(for: source) {
                        SourceBadge(
                            source: source,
                            channel: channel,
                            center: center,
                            outer: outer,
                            isSelected: source.id == selectedID,
                            onSelect: { onSelect(source.id) },
                            onHover: { hovering in
                                if hovering { hoveredID = source.id } else if hoveredID == source.id { hoveredID = nil }
                            },
                            onReturnToMixer: { store.setRoom(false, for: channel) },
                            onBackground: { store.setBackground($0, for: channel) }
                        )
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
            }
            .animation(.smooth(duration: 0.3), value: store.roomSources.map(\.id))
            .overlay(alignment: .bottom) { hints }
            .coordinateSpace(.named(Self.coordinateSpace))
            .contentShape(.rect)
            .dropDestination(for: String.self) { ids, session in
                guard let id = ids.first else { return }
                let offset = CGSize(width: session.location.x - center.x, height: session.location.y - center.y)
                _ = onDrop(id, RoomGeometry.position(forOffset: offset, outer: outer, height: 0))
            }
            .onDropSessionUpdated { session in
                switch session.phase {
                case .entering, .active: isDropTargeted = true
                default: isDropTargeted = false
                }
            }
        }
        .onHover { isPointerInside = $0 }
        .onAppear(perform: installScrollMonitor)
        .onDisappear(perform: removeScrollMonitor)
    }

    /// Мягкая сетка: пол комнаты - радиальная заливка, к краю 8 м растворяется; кольца - бледный пунктир,
    /// внешнее - ещё бледнее. Цвет - `primary` с малой прозрачностью, тема меняет его сама. Пока над планом
    /// тащат строку - пол и кольца в цвете акцента.
    private func drawGrid(in context: inout GraphicsContext, center: CGPoint, outer: CGFloat, highlighted: Bool) {
        let ink: Color = highlighted ? .accentColor : .primary
        let floor = Path(ellipseIn: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
        context.fill(floor, with: .radialGradient(
            Gradient(stops: [
                .init(color: ink.opacity(highlighted ? 0.12 : 0.07), location: 0),
                .init(color: ink.opacity(highlighted ? 0.08 : 0.035), location: 0.75),
                .init(color: ink.opacity(0), location: 1),
            ]),
            center: center, startRadius: 0, endRadius: outer
        ))
        for meters in RoomGeometry.rings {
            let r = RoomGeometry.radius(forDistance: meters, outer: outer)
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            let isOuter = meters == RoomGeometry.rings.last
            let opacity = highlighted ? 0.5 : (isOuter ? 0.08 : 0.14)
            context.stroke(
                Path(ellipseIn: rect),
                with: .color(ink.opacity(opacity)),
                style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 5])
            )
        }
    }

    /// Подписи колец - на самих кольцах, на первой свободной от иконок диагонали; закрыто всё - подпись прячется.
    private func ringLabels(center: CGPoint, outer: CGFloat) -> some View {
        let icons = store.roomSources.compactMap { source -> CGPoint? in
            guard let position = store.channel(for: source)?.position else { return nil }
            let offset = RoomGeometry.offset(for: position, outer: outer)
            return CGPoint(x: center.x + offset.width, y: center.y + offset.height)
        }
        return ForEach(RoomGeometry.rings, id: \.self) { meters in
            let radius = RoomGeometry.radius(forDistance: meters, outer: outer)
            if let point = RoomGeometry.ringLabelCenter(
                ringRadius: radius, center: center, labelSize: Self.ringLabelSize, icons: icons, iconRadius: Self.iconClearance
            ) {
                Text("\(Int(meters)) м")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, Spacing.xs)
                    .background(.background, in: .capsule)
                    .position(point)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Рамка подписи кольца ("8 м", caption2 + поля `Spacing.xs`) и радиус вокруг центра иконки, который она не задевает
    /// (иконка 36 pt, рамка выделения, подъём ×1,2).
    private static let ringLabelSize = CGSize(width: 32, height: 14)
    private static let iconClearance: CGFloat = 26

    /// Стеклянные подсказки внизу плана: пустая комната и "отпустите здесь" во время перетаскивания строки.
    @ViewBuilder private var hints: some View {
        GlassEffectContainer {
            if isDropTargeted {
                hint("Отпустите, чтобы поставить в комнату", systemImage: "arrow.down.circle")
            } else if store.roomSources.isEmpty {
                hint("Перетащите сюда приложение или нажмите \(Image(systemName: "circle.dotted.circle")) в его строке",
                     systemImage: nil)
            }
        }
        .padding(.bottom, Spacing.m)
        .padding(.horizontal, Spacing.l)
        .animation(.smooth(duration: 0.25), value: isDropTargeted)
        .allowsHitTesting(false)
    }

    private func hint(_ text: LocalizedStringKey, systemImage: String?) -> some View {
        Group {
            if let systemImage {
                Label(text, systemImage: systemImage)
            } else {
                Text(text)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        // Одна строка - капсула; если узкий план перенёс текст - скруглённый прямоугольник, а не "таблетка".
        .glassEffect(.regular, in: .rect(cornerRadius: Spacing.l))
        .transition(.opacity)
    }

    // MARK: - Колесо мыши

    /// В SwiftUI на macOS нет обработчика колеса - берём события окна, пока курсор над иконкой.
    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            // NSEvent не Sendable - в изолированный контекст передаём только числа.
            let precise = event.hasPreciseScrollingDeltas
            let deltaY = event.scrollingDeltaY
            let consumed = MainActor.assumeIsolated { handleScroll(deltaY: deltaY, precise: precise) }
            return consumed ? nil : event
        }
    }

    private func removeScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }

    /// `true` - событие съедено.
    private func handleScroll(deltaY: CGFloat, precise: Bool) -> Bool {
        guard let targetID = hoveredID ?? (isPointerInside ? selectedID : nil),
              let source = store.roomSources.first(where: { $0.id == targetID }),
              let channel = store.channel(for: source),
              let position = channel.position else { return false }
        let steps: Int
        if precise {
            scrollAccumulator += deltaY
            steps = Int(scrollAccumulator / Self.preciseScrollStep)
            scrollAccumulator -= CGFloat(steps) * Self.preciseScrollStep
        } else {
            steps = deltaY > 0 ? 1 : (deltaY < 0 ? -1 : 0)
        }
        guard steps != 0 else { return true }
        var next = position
        next.y = RoomGeometry.height(position.y, steppedBy: steps)
        channel.position = next
        return true
    }
}
