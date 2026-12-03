import AppKit
import SwiftUI

/// Вид сверху: кольца 1/2/4/8 м, слушатель в центре (вверх - экран), источники-иконки.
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
                Canvas { context, _ in drawRings(in: &context, center: center, outer: outer, highlighted: isDropTargeted) }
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
                    }
                }
            }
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

    private func drawRings(in context: inout GraphicsContext, center: CGPoint, outer: CGFloat, highlighted: Bool) {
        for meters in RoomGeometry.rings {
            let r = RoomGeometry.radius(forDistance: meters, outer: outer)
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            context.stroke(Path(ellipseIn: rect), with: highlighted ? .style(.tint) : .style(.separator), lineWidth: 1)
            let label = Text("\(Int(meters)) м").font(.caption2).foregroundStyle(.tertiary)
            // Подпись справа-сверху под 45°, где её реже закрывают иконки.
            let angle = -CGFloat.pi / 4
            context.draw(label, at: CGPoint(x: center.x + r * cos(angle) + 4, y: center.y + r * sin(angle) - 4), anchor: .bottomLeading)
        }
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
