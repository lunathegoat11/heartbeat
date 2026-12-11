import AppKit
import SwiftUI
import HeartbeatKit

/// One narrow item with CPU and memory stacked (fits beside a notch), or one item per metric.
enum MenuBarLayout: String, CaseIterable, Identifiable {
    case compact, separate
    var id: String { rawValue }
    var label: String { self == .compact ? "One compact item" : "One item per metric" }
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case both, value, graph
    var id: String { rawValue }
    var label: String {
        switch self {
        case .both: "Value and graph"
        case .value: "Value only"
        case .graph: "Graph only"
        }
    }
}

enum MenuBarMetric: String, CaseIterable {
    case cpu, memory

    var label: String { self == .cpu ? "CPU" : "MEM" }
    var visibilityKey: String { "showMenuBar.\(rawValue)" }
}

@MainActor
final class StatusBarController: NSObject {
    private let store: MonitorStore
    private var items: [String: NSStatusItem] = [:]
    private let popover = NSPopover()
    private var defaultsObserver: NSObjectProtocol?
    private var currentLayout: MenuBarLayout?

    init(store: MonitorStore, openMainWindow: @escaping () -> Void) {
        self.store = store
        super.init()

        UserDefaults.standard.register(defaults: [
            MenuBarMetric.cpu.visibilityKey: true,
            MenuBarMetric.memory.visibilityKey: true,
            "menuBarStyle": MenuBarStyle.both.rawValue,
            "menuBarLayout": MenuBarLayout.compact.rawValue,
        ])

        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(
            rootView: ThemedRoot {
                PopoverView(openMainWindow: { [weak self] in
                    self?.popover.performClose(nil)
                    openMainWindow()
                })
            }.environment(store))

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func makeItem(_ key: String) -> NSStatusItem {
        if let item = items[key] { return item }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "heartbeat.\(key)"
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        item.button?.imagePosition = .imageLeading
        items[key] = item
        return item
    }

    private func removeAllItems() {
        for item in items.values { NSStatusBar.system.removeStatusItem(item) }
        items.removeAll()
    }

    func refresh() {
        let defaults = UserDefaults.standard
        let layout = MenuBarLayout(rawValue: defaults.string(forKey: "menuBarLayout") ?? "") ?? .compact
        if layout != currentLayout {
            removeAllItems()
            currentLayout = layout
            if layout == .compact {
                _ = makeItem("compact")
            } else {
                MenuBarMetric.allCases.forEach { _ = makeItem($0.rawValue) }
            }
        }

        let snapshot = store.snapshot
        let readings: [MenuBarMetric: (value: Double, history: [Double], strained: Bool)] = [
            .cpu: (snapshot?.cpu.total ?? 0, store.cpuHistory, snapshot?.cpuStrained ?? false),
            .memory: (snapshot?.memory.usedFraction ?? 0, store.memoryHistory, snapshot?.memoryStrained ?? false),
        ]

        if layout == .compact, let button = items["compact"]?.button {
            let lines = MenuBarMetric.allCases.map { metric in
                (label: metric.label,
                 value: snapshot == nil ? "–" : Format.percent(readings[metric]!.value),
                 strained: readings[metric]!.strained)
            }
            button.attributedTitle = NSAttributedString(string: "")
            button.image = CompactLabel.image(lines: lines)
            button.toolTip = lines.contains { $0.strained } ? "Something is under strain. Click for details." : "Heartbeat"
            return
        }

        let style = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .both
        // Keep at least one item visible, or the app would become unreachable.
        let anyVisible = MenuBarMetric.allCases.contains { defaults.bool(forKey: $0.visibilityKey) }

        for metric in MenuBarMetric.allCases {
            guard let item = items[metric.rawValue] else { continue }
            item.isVisible = anyVisible ? defaults.bool(forKey: metric.visibilityKey) : metric == .cpu
            guard let button = item.button, let reading = readings[metric] else { continue }

            if style == .graph {
                button.attributedTitle = NSAttributedString(string: "")
            } else {
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                ]
                if reading.strained { attributes[.foregroundColor] = NSColor.systemRed }
                let text = snapshot == nil ? "\(metric.label) –" : "\(metric.label) \(Format.percent(reading.value))"
                button.attributedTitle = NSAttributedString(string: (style == .both ? " " : "") + text, attributes: attributes)
            }
            button.image = style == .value ? nil
                : Sparkline.image(values: Array(reading.history.suffix(20)), tint: reading.strained ? .systemRed : nil)
            button.toolTip = reading.strained
                ? (metric == .cpu ? "CPU is above 90%" : "macOS reports memory pressure")
                : "Heartbeat"
        }
    }
}

/// Two tiny stacked lines ("CPU 23%" over "MEM 70%"), about 46 points wide.
enum CompactLabel {
    static func image(lines: [(label: String, value: String, strained: Bool)]) -> NSImage {
        let labelFont = NSFont.systemFont(ofSize: 7.5, weight: .semibold)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let anyStrained = lines.contains { $0.strained }
        let size = NSSize(width: 46, height: 22)

        let image = NSImage(size: size, flipped: true) { _ in
            for (index, line) in lines.prefix(2).enumerated() {
                let color: NSColor = line.strained ? .systemRed : (anyStrained ? .labelColor : .black)
                let y = CGFloat(index) * 11
                NSAttributedString(string: line.label, attributes: [.font: labelFont, .foregroundColor: color])
                    .draw(at: NSPoint(x: 0, y: y + 1.5))
                let value = NSAttributedString(string: line.value, attributes: [.font: valueFont, .foregroundColor: color])
                value.draw(at: NSPoint(x: size.width - value.size().width, y: y))
            }
            return true
        }
        // A template image follows the menu bar's light/dark colour; red needs a real colour.
        image.isTemplate = !anyStrained
        return image
    }
}

enum Sparkline {
    /// A tiny bar chart. Without a tint it is a template image, so the menu bar colours it.
    static func image(values: [Double], tint: NSColor?, size: NSSize = NSSize(width: 26, height: 15)) -> NSImage {
        let slots = 20
        let image = NSImage(size: size, flipped: false) { rect in
            let width = rect.width / CGFloat(slots)
            NSColor.black.withAlphaComponent(0.18).setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: 1).fill()
            (tint ?? .black).setFill()
            let offset = slots - values.count
            for (index, value) in values.enumerated() {
                let height = max(1, (rect.height - 1) * CGFloat(min(max(value, 0), 1)))
                NSRect(x: CGFloat(offset + index) * width, y: 0,
                       width: max(width - 0.4, 0.6), height: height).fill()
            }
            return true
        }
        image.isTemplate = tint == nil
        return image
    }
}
