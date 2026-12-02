import SwiftUI

final class OverviewLayout: ObservableObject {
    enum Destination { case first, position(of: String) }

    @Published private(set) var preferredIDs: [String] = []
    private(set) var scope = UUID()
    private var automaticIDs: [String] = []
    private var storageKey: String?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func receive(_ fleet: Fleet, from hub: URL) {
        let key = "overviewOrder.v1.\(fleet.demo ? "demo" : "live").\(hub.absoluteString)"
        automaticIDs = fleet.devices.sorted(by: Device.overviewOrder).map(\.id)
        if key != storageKey {
            storageKey = key
            scope = UUID()
            var seen = Set<String>()
            preferredIDs = (defaults.stringArray(forKey: key) ?? []).filter { seen.insert($0).inserted }
        }
        guard !preferredIDs.isEmpty else { return }
        // Keep temporarily missing devices in their slots and append new arrivals.
        let known = Set(preferredIDs)
        let arrivals = automaticIDs.filter { !known.contains($0) }
        if !arrivals.isEmpty { save(preferredIDs + arrivals) }
    }

    func ordered(_ devices: [Device]) -> [Device] {
        guard !preferredIDs.isEmpty else { return devices.sorted(by: Device.overviewOrder) }
        let ranks = Dictionary(uniqueKeysWithValues: preferredIDs.enumerated().map { ($0.element, $0.offset) })
        return devices.sorted { left, right in
            let a = ranks[left.id] ?? Int.max, b = ranks[right.id] ?? Int.max
            return a == b ? Device.overviewOrder(left, right) : a < b
        }
    }

    @discardableResult
    func move(_ id: String, to destination: Destination, in scope: UUID) -> Bool {
        guard self.scope == scope, automaticIDs.contains(id) else { return false }
        var ids = preferredIDs.isEmpty ? automaticIDs : preferredIDs
        guard let source = ids.firstIndex(of: id) else { return false }
        let target: Int
        switch destination {
        case .first: target = 0
        case .position(let other):
            guard other != id, automaticIDs.contains(other), let index = ids.firstIndex(of: other) else { return false }
            target = index
        }
        ids.remove(at: source)
        ids.insert(id, at: target)
        if ids != preferredIDs { save(ids) }
        return true
    }

    func restoreDefault(in scope: UUID) {
        guard self.scope == scope else { return }
        save([])
    }

    private func save(_ ids: [String]) {
        guard let storageKey else { return }
        preferredIDs = ids
        if ids.isEmpty { defaults.removeObject(forKey: storageKey) }
        else { defaults.set(ids, forKey: storageKey) }
    }
}

private struct CardFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

struct OverviewGrid: View {
    @ObservedObject var layout: OverviewLayout
    let devices: [Device]
    let stale: Bool
    let arranging: Bool
    let open: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var coordinates
    @ViewState private var frames = CardFrames.defaultValue
    @ViewState private var drag: CardDrag?
    @GestureState private var tracking = false

    private struct CardDrag {
        let id: String
        let translation: CGSize
        let target: String?
    }

    private var placementAnimation: Animation? {
        reduceMotion ? nil : .interactiveSpring(response: 0.28, dampingFraction: 0.90, blendDuration: 0.12)
    }

    private func target(at point: CGPoint) -> String? {
        frames.first { $0.value.contains(point) }?.key
    }

    private func move(_ id: String, to destination: OverviewLayout.Destination, in scope: UUID) {
        withAnimation(placementAnimation) {
            drag = nil
            _ = layout.move(id, to: destination, in: scope)
        }
    }

    private func reorder(_ id: String, in scope: UUID) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(coordinates))
            .updating($tracking) { _, active, _ in active = true }
            .onChanged { value in
                drag = CardDrag(id: id, translation: value.translation, target: target(at: value.location))
            }
            .onEnded { value in
                if let target = target(at: value.location) {
                    move(id, to: .position(of: target), in: scope)
                } else {
                    withAnimation(placementAnimation) { drag = nil }
                }
            }
    }

    // Compute the compact cards' preview from the stationary grid slots. Updating
    // offsets leaves hit testing stable and never writes the preview to preferences.
    private func previewOffsets(for ids: [String]) -> [String: CGSize] {
        guard arranging, !reduceMotion, let drag, let target = drag.target,
              let from = ids.firstIndex(of: drag.id), let to = ids.firstIndex(of: target), from != to else { return [:] }
        var preview = ids
        preview.remove(at: from)
        preview.insert(drag.id, at: to)
        var offsets: [String: CGSize] = [:]
        for (slot, id) in zip(ids, preview) where slot != id && id != drag.id {
            guard let placed = frames[slot], let current = frames[id] else { continue }
            offsets[id] = CGSize(width: placed.minX - current.minX, height: placed.minY - current.minY)
        }
        return offsets
    }

    var body: some View {
        let scope = layout.scope
        let cards = layout.ordered(devices)
        let offsets = previewOffsets(for: cards.map(\.id))
        VStack(alignment: .leading, spacing: 12) {
            if arranging {
                HStack {
                    Text(L("拖动卡片调整顺序，或右键移到最前。", "Drag cards to reorder, or right-click to move one to the front."))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("恢复默认排序", "Restore Default Order")) { withAnimation(placementAnimation) { layout.restoreDefault(in: scope) } }
                        .disabled(layout.preferredIDs.isEmpty)
                        .accessibilityIdentifier("overview.order.reset")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 14, alignment: .top)],
                      alignment: .leading, spacing: 14) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, device in
                    let card = FleetDeviceCard(device: device, stale: stale, arranging: arranging)
                    let previous = index > 0 ? cards[index - 1].id : nil
                    let next = index + 1 < cards.count ? cards[index + 1].id : nil
                    let held = drag?.id == device.id
                    Group {
                        if arranging {
                            card.accessibilityElement(children: .ignore)
                                .accessibilityLabel(device.name)
                                .accessibilityValue(L("第 \(index + 1) 位，共 \(cards.count) 台", "Position \(index + 1) of \(cards.count)"))
                                .accessibilityAdjustableAction { direction in
                                    if let neighbor = direction == .increment ? next : previous {
                                        move(device.id, to: .position(of: neighbor), in: scope)
                                    }
                                }
                                .accessibilityIdentifier("overview.arrange.\(device.id)")
                        } else {
                            Button { open(device.id) } label: { card }
                                .buttonStyle(.plain).accessibilityIdentifier("console.open.\(device.id)")
                        }
                    }
                    .shadow(color: held && !reduceMotion ? .black.opacity(0.15) : .clear,
                            radius: held && !reduceMotion ? 5 : 0, y: 2)
                    .offset(offsets[device.id] ?? .zero)
                    .animation(placementAnimation, value: drag?.target)
                    .opacity(held && reduceMotion ? 0.72 : 1)
                    .offset(held && !reduceMotion ? drag?.translation ?? .zero : .zero)
                    .allowsHitTesting(false)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: CardFrames.self, value: [device.id: proxy.frame(in: .named(coordinates))])
                        }
                        if held && !reduceMotion && (!arranging || drag?.target == nil || drag?.target == device.id) {
                            RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        // Keep pointer tracking on the stationary slot. Only one of a
                        // drag or a click can finish; the native button still handles
                        // keyboard and accessibility activation.
                        let surface = Color.clear.contentShape(Rectangle())
                        if arranging {
                            surface.gesture(reorder(device.id, in: scope))
                                .accessibilityHidden(true)
                        } else {
                            surface.gesture(reorder(device.id, in: scope).exclusively(before:
                                TapGesture().onEnded { open(device.id) }
                            ))
                            .accessibilityHidden(true)
                        }
                        if !held && drag?.target == device.id {
                            RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentColor, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .zIndex(held ? 1 : 0)
                    .contextMenu {
                        Button(L("移到最前", "Move to Front")) { move(device.id, to: .first, in: scope) }
                            .disabled(layout.preferredIDs.first == device.id)
                        Button(L("前移一位", "Move Earlier")) {
                            if let previous { move(device.id, to: .position(of: previous), in: scope) }
                        }.disabled(previous == nil)
                        Button(L("后移一位", "Move Later")) {
                            if let next { move(device.id, to: .position(of: next), in: scope) }
                        }.disabled(next == nil)
                    }
                    .accessibilityAction(named: L("移到最前", "Move to Front")) { move(device.id, to: .first, in: scope) }
                }
            }
            .coordinateSpace(name: coordinates)
            .onPreferenceChange(CardFrames.self) { frames = $0 }
            .onChange(of: tracking) { active in
                if !active, drag != nil { withAnimation(placementAnimation) { drag = nil } }
            }
            .onChange(of: scope) { _ in drag = nil }
        }
    }
}
