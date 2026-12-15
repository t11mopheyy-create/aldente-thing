// Power-flow diagram (charger / battery → MacBook → chip / USB-C / rest), monochrome, drawn with
// Core Animation layers. Once a second the layers get new geometry; the system
// render server animates the change on the GPU, so the app's own CPU time
// stays near zero even while the popover is open.

import AppKit
import SwiftUI


// He reads watts at a glance: whole numbers from 10 W up, one decimal only below that.
func wattsNumber(_ watts: Double) -> String {
    let tenths = (watts * 10).rounded() / 10
    return tenths >= 10 ? String(Int(watts.rounded())) : String(format: "%.1f", tenths)
}

func wattsText(_ watts: Double) -> String { wattsNumber(watts) + " W" }

/// One decimal always: tooltips, where the exact number is the point.
func wattsExact(_ watts: Double) -> String { String(format: "%.1f W", watts) }

/// Rounding step for every number in the diagram: 1 W when the Mac draws 10 W or more, else 0.1 W.
func flowStep(forSystem system: Double) -> Double { (system * 10).rounded() / 10 >= 10 ? 1 : 0.1 }

func flowText(_ watts: Double, step: Double) -> String {
    step >= 1 ? "\(Int(watts.rounded())) W" : String(format: "%.1f W", watts)
}

func batterySymbol(percent: Int?, charging: Bool) -> String {
    if charging { return "battery.100percent.bolt" }
    switch percent ?? 100 {
    case ..<13: return "battery.0percent"
    case ..<38: return "battery.25percent"
    case ..<63: return "battery.50percent"
    case ..<88: return "battery.75percent"
    default: return "battery.100percent"
    }
}

// MARK: - Graph

struct FlowNode: Identifiable {
    let id: String
    let column: Int
    let order: Int
    let value: Double
    let icon: String
    let label: String?
    let help: String
    var rect = CGRect.zero
}

struct FlowLink: Identifiable {
    let id: String
    let from: String
    let to: String
    let value: Double
    var shown: Double = 0   // value as printed: rounded so a node's parts add up to its total
    var x0: CGFloat = 0, a0: CGFloat = 0, b0: CGFloat = 0
    var x1: CGFloat = 0, a1: CGFloat = 0, b1: CGFloat = 0
    var labelPoint: CGPoint { CGPoint(x: (x0 + x1) / 2, y: (a0 + b0 + a1 + b1) / 4) }

    var path: CGPath {
        // Always the same element list (move, curve, line, curve, close) so
        // Core Animation can interpolate between any two ribbons.
        let path = CGMutablePath()
        let mid = (x0 + x1) / 2
        path.move(to: CGPoint(x: x0, y: a0))
        path.addCurve(to: CGPoint(x: x1, y: a1), control1: CGPoint(x: mid, y: a0), control2: CGPoint(x: mid, y: a1))
        path.addLine(to: CGPoint(x: x1, y: b1))
        path.addCurve(to: CGPoint(x: x0, y: b0), control1: CGPoint(x: mid, y: b1), control2: CGPoint(x: mid, y: b0))
        path.closeSubpath()
        return path
    }
}

/// Sankey layout in three columns: sources | MacBook (+ battery when charging) | chip, USB-C, rest.
struct FlowGraph {
    static let nodeWidth: CGFloat = 50
    static let nodeGap: CGFloat = 6
    static let minNode: CGFloat = 44
    static let ribbonGap: CGFloat = 4
    static let ribbonInset: CGFloat = 1.5

    private(set) var nodes: [FlowNode] = []
    private(set) var links: [FlowLink] = []
    private(set) var step = 1.0   // rounding of the printed numbers, see flowStep

    init(sample s: PowerSample, size: CGSize) {
        let system = s.system
        step = flowStep(forSystem: system)
        let discharge = s.battery < -0.3 ? -s.battery : 0
        let charge = s.battery > 0.3 && s.plugged ? s.battery : 0
        let percent = s.info.percent
        let percentLabel = percent.map { "\($0)%" }

        if s.plugged {
            // Discharging on a charger: the port's measured power is what the charger
            // gives, the battery covers the rest. Otherwise the charger covers it all.
            let fromAdapter = discharge > 0 ? min(s.adapterIn, system) : system
            let fromBattery = max(system - fromAdapter, 0)
            let adapterOut = fromAdapter + charge
            if fromBattery > 0 {
                nodes.append(FlowNode(id: "battery", column: 0, order: 0, value: fromBattery,
                                      icon: batterySymbol(percent: percent, charging: false),
                                      label: percentLabel, help: "Battery covers what the charger can't: \(wattsExact(fromBattery))"))
                links.append(FlowLink(id: "battery>mac", from: "battery", to: "mac", value: fromBattery))
            }
            let rated = s.info.adapterWatts.map { " · rated \($0) W" } ?? ""
            nodes.append(FlowNode(id: "adapter", column: 0, order: 1, value: adapterOut,
                                  icon: "powerplug",
                                  label: flowText(adapterOut, step: step),
                                  help: "Charger delivers \(wattsExact(adapterOut))\(rated)"))
            links.append(FlowLink(id: "adapter>mac", from: "adapter", to: "mac", value: fromAdapter))
            if charge > 0 {
                nodes.append(FlowNode(id: "battery", column: 1, order: 0, value: charge,
                                      icon: batterySymbol(percent: percent, charging: true),
                                      label: percentLabel, help: "Charging the battery: \(wattsExact(charge))"))
                links.append(FlowLink(id: "adapter>battery", from: "adapter", to: "battery", value: charge))
            }
        } else {
            nodes.append(FlowNode(id: "battery", column: 0, order: 0, value: system,
                                  icon: batterySymbol(percent: percent, charging: false),
                                  label: percentLabel, help: "Running on battery: \(wattsExact(system))"))
            links.append(FlowLink(id: "battery>mac", from: "battery", to: "mac", value: system))
        }

        nodes.append(FlowNode(id: "mac", column: 1, order: 1, value: system, icon: "laptopcomputer",
                              label: flowText(system, step: step), help: "MacBook draws \(wattsExact(system))"))

        // The Mac's draw splits into the chip, devices charging from USB-C ports, and the rest.
        let portsWatts = min(s.portsWatts, system)
        if s.chip != nil || portsWatts > 0 {
            let chipWatts = min(s.chip?.total ?? 0, max(system - portsWatts, 0))
            let rest = max(system - chipWatts - portsWatts, 0)
            if let chip = s.chip {
                let breakdown = String(format: "CPU %.1f W · GPU %.1f W · AI (Neural Engine) %.1f W · Memory %.1f W",
                                       chip.cpu, chip.gpu, chip.ane, chip.dram)
                nodes.append(FlowNode(id: "chip", column: 2, order: 0, value: chipWatts, icon: "cpu",
                                      label: nil, help: "Chip: \(breakdown)"))
                links.append(FlowLink(id: "mac>chip", from: "mac", to: "chip", value: chipWatts))
            }
            if portsWatts > 0 {
                let detail = s.ports.map {
                    String(format: "port %d: %.1f V × %.2f A = %.1f W", $0.port, $0.volts, $0.amps, $0.watts)
                }.joined(separator: " · ")
                nodes.append(FlowNode(id: "ports", column: 2, order: 1, value: portsWatts, icon: "cable.connector",
                                      label: s.ports.count > 1 ? "\(s.ports.count) ports" : nil,
                                      help: "Devices powered from USB-C — \(detail)"))
                links.append(FlowLink(id: "mac>ports", from: "mac", to: "ports", value: portsWatts))
            }
            nodes.append(FlowNode(id: "rest", column: 2, order: 2, value: rest, icon: "ellipsis",
                                  label: nil, help: "Everything else: display, SSD, Wi-Fi, speakers, keyboard light"))
            links.append(FlowLink(id: "mac>rest", from: "mac", to: "rest", value: rest))
        }

        roundFlows(system: system, step: step)
        layout(in: size)
    }

    /// Sets each ribbon's printed value. Flows into and out of the MacBook are rounded
    /// together (largest remainder), so the numbers on screen always add up to its total.
    private mutating func roundFlows(system: Double, step: Double) {
        let total = (system / step).rounded() * step
        for group in [["battery>mac", "adapter>mac"], ["mac>chip", "mac>ports", "mac>rest"]] {
            let members = links.indices.filter { group.contains(links[$0].id) }
            let parts = FlowGraph.roundTogether(members.map { links[$0].value }, total: total, step: step)
            for (i, part) in zip(members, parts) { links[i].shown = part }
        }
        for i in links.indices where links[i].id == "adapter>battery" {
            links[i].shown = (links[i].value / step).rounded() * step
        }
    }

    private static func roundTogether(_ parts: [Double], total: Double, step: Double) -> [Double] {
        let units = parts.map { max($0, 0) / step }
        var whole = units.map { $0.rounded(.down) }
        var missing = Int((total / step).rounded() - whole.reduce(0, +))
        for i in units.indices.sorted(by: { units[$0] - whole[$0] > units[$1] - whole[$1] }) where missing > 0 {
            whole[i] += 1
            missing -= 1
        }
        return whole.map { $0 * step }
    }

    private mutating func layout(in size: CGSize) {
        let width = FlowGraph.nodeWidth
        let columnX: [CGFloat] = [0, (size.width - width) / 2, size.width - width]

        for column in 0..<3 {
            let members = nodes.indices
                .filter { nodes[$0].column == column }
                .sorted { nodes[$0].order < nodes[$1].order }
            guard !members.isEmpty else { continue }
            let count = CGFloat(members.count)
            let free = size.height - FlowGraph.nodeGap * (count - 1) - FlowGraph.minNode * count
            let total = members.reduce(0.0) { $0 + max(nodes[$1].value, 0) }
            var y: CGFloat = 0
            for i in members {
                let share = total > 0 ? max(nodes[i].value, 0) / total : 1 / Double(members.count)
                let height = members.count == 1 ? size.height : FlowGraph.minNode + free * share
                nodes[i].rect = CGRect(x: columnX[column], y: y, width: width, height: height)
                y += height + FlowGraph.nodeGap
            }
        }

        // Pixels per watt for ribbon thickness: the fullest column fills the height,
        // so a ~0 W flow is a hairline even when its node has the minimum height.
        let busiest = (0..<3).map { column in
            nodes.filter { $0.column == column }.reduce(0.0) { $0 + max($1.value, 0) }
        }.max() ?? 0
        let pointsPerWatt = busiest > 0 ? size.height / busiest : 0

        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })

        for node in nodes {
            // Outgoing ribbons share the node's right edge, incoming ones its left edge,
            // both ordered top to bottom by the node on the other end.
            let outgoing = links.indices
                .filter { links[$0].from == node.id }
                .sorted { (byID[links[$0].to]?.rect.minY ?? 0) < (byID[links[$1].to]?.rect.minY ?? 0) }
            for (i, a, b) in FlowGraph.partition(node.rect, outgoing.map { ($0, links[$0].value) }, pointsPerWatt) {
                links[i].x0 = node.rect.maxX + FlowGraph.ribbonGap
                links[i].a0 = a
                links[i].b0 = b
            }
            let incoming = links.indices
                .filter { links[$0].to == node.id }
                .sorted { (byID[links[$0].from]?.rect.minY ?? 0) < (byID[links[$1].from]?.rect.minY ?? 0) }
            for (i, a, b) in FlowGraph.partition(node.rect, incoming.map { ($0, links[$0].value) }, pointsPerWatt) {
                links[i].x1 = node.rect.minX - FlowGraph.ribbonGap
                links[i].a1 = a
                links[i].b1 = b
            }
        }
    }

    /// Splits a node edge between its ribbons by watts; a ribbon thinner than its
    /// share (a tiny flow on a minimum-height node) sits centred in that share.
    private static func partition(_ rect: CGRect, _ items: [(Int, Double)], _ pointsPerWatt: Double) -> [(Int, CGFloat, CGFloat)] {
        let total = items.reduce(0.0) { $0 + max($1.1, 0) }
        var y = rect.minY
        return items.map { index, value in
            let share = total > 0 ? max(value, 0) / total : 1 / Double(items.count)
            let slot = rect.height * share
            let thickness = min(slot - 2 * ribbonInset, max(value, 0) * pointsPerWatt)
            let ribbon = max(thickness, 0.5)
            let top = y + (slot - ribbon) / 2
            y += slot
            return (index, top, top + ribbon)
        }
    }
}

// MARK: - Layers

final class FlowLayerView: NSView, NSViewToolTipOwner {
    private static let linkIDs = ["battery>mac", "adapter>mac", "adapter>battery", "mac>chip", "mac>ports", "mac>rest"]
    private static let nodeIDs = ["battery", "adapter", "mac", "chip", "ports", "rest"]
    // Values arrive once a second: a ~1 s glide with a soft ease-out reads as
    // continuous motion instead of stop-and-go.
    private static let duration: CFTimeInterval = 0.95
    private static let timing = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)

    private final class NodeLayers {
        let box = CALayer()
        let icon = CALayer()
        let label = CATextLayer()
        var iconKey = ""
        var visible = false
    }

    private final class LinkLayers {
        let fill = CAGradientLayer()
        let shape = CAShapeLayer()
        let pill = CALayer()        // backdrop for a label sitting on a thin ribbon
        let label = CATextLayer()
        var visible = false
    }

    private var nodeLayers: [String: NodeLayers] = [:]
    private var linkLayers: [String: LinkLayers] = [:]
    private var graph: FlowGraph?
    private var tooltipRects: [CGRect] = []

    private static let ribbonFont: NSFont = rounded(NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium))
    private static let nodeFont: NSFont = rounded(NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold))
    private static let labelHeight: CGFloat = 18
    private static let thinRibbon: CGFloat = 22     // below this the label gets a backdrop pill
    private static let hiddenBelow = 0.3            // W; smaller flows are not drawn

    private static func rounded(_ font: NSFont) -> NSFont {
        guard let descriptor = font.fontDescriptor.withDesign(.rounded) else { return font }
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true

        let noFade: [String: CAAction] = ["contents": NSNull()]
        for id in FlowLayerView.linkIDs {
            let link = LinkLayers()
            link.fill.frame = bounds
            link.fill.mask = link.shape
            link.shape.frame = bounds
            link.fill.opacity = 0
            link.label.font = FlowLayerView.ribbonFont
            link.label.fontSize = FlowLayerView.ribbonFont.pointSize
            link.label.alignmentMode = .center
            link.label.actions = noFade
            link.pill.cornerRadius = 5
            link.pill.cornerCurve = .continuous
            link.pill.opacity = 0
            link.pill.addSublayer(link.label)
            linkLayers[id] = link
            root.addSublayer(link.fill)
        }
        for id in FlowLayerView.nodeIDs {
            let node = NodeLayers()
            node.box.cornerRadius = 9
            node.box.cornerCurve = .continuous
            node.box.borderWidth = 0.75
            node.box.opacity = 0
            node.icon.contentsGravity = .resizeAspect
            node.icon.actions = noFade
            node.label.font = FlowLayerView.nodeFont
            node.label.fontSize = FlowLayerView.nodeFont.pointSize
            node.label.alignmentMode = .center
            node.label.bounds = CGRect(x: 0, y: 0, width: FlowGraph.nodeWidth - 4, height: 14)
            node.label.actions = noFade
            node.box.addSublayer(node.icon)
            node.box.addSublayer(node.label)
            nodeLayers[id] = node
            root.addSublayer(node.box)
        }
        for id in FlowLayerView.linkIDs {
            if let pill = linkLayers[id]?.pill { root.addSublayer(pill) }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for node in nodeLayers.values {
            node.label.contentsScale = scale
            node.icon.contentsScale = scale
            node.iconKey = "" // re-rasterize the symbol at the new scale
        }
        for link in linkLayers.values { link.label.contentsScale = scale; link.pill.contentsScale = scale }
        if let graph { apply(graph, animated: false) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let graph { apply(graph, animated: false) }
    }

    func show(_ newGraph: FlowGraph) {
        let animated = graph != nil && window != nil
        graph = newGraph
        apply(newGraph, animated: animated)
    }

    private func apply(_ graph: FlowGraph, animated: Bool) {
        // One ink, different strengths: white on dark, black on light. No colours.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = dark ? NSColor.white : NSColor.black
        let nodeFill = ink.withAlphaComponent(dark ? 0.07 : 0.045).cgColor
        let nodeBorder = ink.withAlphaComponent(dark ? 0.13 : 0.10).cgColor
        let nodeText = ink.withAlphaComponent(0.5).cgColor
        let ribbonColors = [ink.withAlphaComponent(dark ? 0.20 : 0.14).cgColor, ink.withAlphaComponent(dark ? 0.11 : 0.07).cgColor]
        let labelColor = ink.withAlphaComponent(0.9).cgColor
        let pillColor = (dark ? NSColor(white: 0.13, alpha: 0.85) : NSColor(white: 0.97, alpha: 0.85)).cgColor
        let height = max(bounds.height, 1)
        let scale = window?.backingScaleFactor ?? 2
        let width = max(bounds.width, 1)

        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? FlowLayerView.duration : 0)
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationTimingFunction(FlowLayerView.timing)

        for id in FlowLayerView.linkIDs {
            guard let layers = linkLayers[id] else { continue }
            guard let link = graph.links.first(where: { $0.id == id }) else {
                layers.fill.opacity = 0
                layers.pill.opacity = 0
                layers.visible = false
                continue
            }
            // Label: kept inside the diagram, on a backdrop when the ribbon is too thin to hold it.
            let text = flowText(link.shown, step: graph.step)
            let textWidth = ceil((text as NSString).size(withAttributes: [.font: FlowLayerView.ribbonFont]).width)
            let pillSize = CGSize(width: textWidth + 12, height: FlowLayerView.labelHeight)
            let margin = pillSize.height / 2 + 4
            let point = CGPoint(x: link.labelPoint.x, y: min(max(link.labelPoint.y, margin), height - margin))
            // Thickness across the ribbon at its middle: the curve's slope there is 2·Δy/Δx,
            // so a steep ribbon is thinner than its vertical height suggests.
            let rise = (link.a1 + link.b1 - link.a0 - link.b0) / 2
            let slope = 2 * rise / max(link.x1 - link.x0, 1)
            let thickness = ((link.b0 - link.a0) + (link.b1 - link.a1)) / 2 / (1 + slope * slope).squareRoot()
            let shown = link.value >= FlowLayerView.hiddenBelow
            if !layers.visible {
                // Appear in place (fade), don't morph from wherever it was last time.
                without {
                    layers.shape.path = link.path
                    layers.pill.position = point
                }
            }
            setPath(layers.shape, link.path, animated: animated && layers.visible)
            layers.fill.colors = ribbonColors
            layers.fill.startPoint = CGPoint(x: link.x0 / width, y: 0.5)
            layers.fill.endPoint = CGPoint(x: link.x1 / width, y: 0.5)
            layers.pill.bounds = CGRect(origin: .zero, size: pillSize)
            layers.pill.position = point
            layers.pill.backgroundColor = thickness < FlowLayerView.thinRibbon ? pillColor : NSColor.clear.cgColor
            layers.label.string = text
            layers.label.foregroundColor = labelColor
            layers.label.frame = CGRect(x: 0, y: 0.5, width: pillSize.width, height: pillSize.height)
            layers.fill.opacity = shown ? 1 : 0   // a ~0 W flow is no ribbon at all, not a stray hairline
            layers.pill.opacity = shown && link.shown > 0 ? 1 : 0   // no "0 W" on a sliver
            layers.visible = true
        }

        for id in FlowLayerView.nodeIDs {
            guard let layers = nodeLayers[id] else { continue }
            guard let node = graph.nodes.first(where: { $0.id == id }) else {
                layers.box.opacity = 0
                layers.visible = false
                continue
            }
            let iconKey = "\(node.icon)|\(dark)|\(scale)"
            if layers.iconKey != iconKey, let image = FlowLayerView.symbol(node.icon, tint: ink.withAlphaComponent(0.85)) {
                layers.icon.contents = image.layerContents(forContentsScale: scale)
                layers.icon.contentsScale = scale
                without { layers.icon.bounds = CGRect(origin: .zero, size: image.size) }
                layers.iconKey = iconKey
            }
            let place = {
                layers.box.frame = node.rect
                let center = CGPoint(x: node.rect.width / 2, y: node.rect.height / 2)
                // Icon + caption as one block centred in the node.
                layers.icon.position = CGPoint(x: center.x, y: center.y - (node.label == nil ? 0 : 8))
                layers.label.position = CGPoint(x: center.x, y: center.y + 10)
            }
            if !layers.visible { without(place) }
            place()
            layers.box.backgroundColor = nodeFill
            layers.box.borderColor = nodeBorder
            layers.label.foregroundColor = nodeText
            layers.label.string = node.label ?? ""
            layers.box.opacity = 1
            layers.visible = true
        }

        CATransaction.commit()
        updateTooltips(graph)
    }

    /// A mask layer doesn't animate implicitly, so ribbons get an explicit path
    /// animation that starts wherever the ribbon is on screen right now.
    private func setPath(_ layer: CAShapeLayer, _ path: CGPath, animated: Bool) {
        if animated, let from = layer.presentation()?.path ?? layer.path, from != path {
            let animation = CABasicAnimation(keyPath: "path")
            animation.fromValue = from
            animation.toValue = path
            animation.duration = FlowLayerView.duration
            animation.timingFunction = FlowLayerView.timing
            layer.add(animation, forKey: "path")
        }
        without { layer.path = path }
    }

    private func without(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    /// The symbol in one flat colour, like SwiftUI's foregroundStyle.
    private static func symbol(_ name: String, tint: NSColor) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium)) else { return nil }
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    // Re-register tooltip areas only when nodes really move, so a tooltip
    // being read isn't dismissed by the once-a-second refresh.
    private func updateTooltips(_ graph: FlowGraph) {
        let rects = graph.nodes.map { $0.rect }
        let moved = rects.count != tooltipRects.count
            || zip(rects, tooltipRects).contains { abs($0.minY - $1.minY) > 6 || abs($0.height - $1.height) > 6 || $0.minX != $1.minX }
        guard moved else { return }
        tooltipRects = rects
        removeAllToolTips()
        for rect in rects { addToolTip(rect, owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        graph?.nodes.first { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }?.help ?? ""
    }
}

struct FlowDiagram: NSViewRepresentable {
    let sample: PowerSample
    static let size = CGSize(width: 352, height: 160)

    func makeNSView(context: Context) -> FlowLayerView {
        FlowLayerView(frame: NSRect(origin: .zero, size: FlowDiagram.size))
    }

    func updateNSView(_ view: FlowLayerView, context: Context) {
        view.show(FlowGraph(sample: sample, size: FlowDiagram.size))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FlowLayerView, context: Context) -> CGSize? {
        FlowDiagram.size
    }
}
