import A2UICore
import A2UISwiftUI
import BasicCatalog
import BasicCatalogSwiftUI
import DeckhandCore
import JSONSchema
import SwiftUI

/// Deckhand's A2UI catalog: everything in the basic catalog, plus components made for servers — a metric tile,
/// a service row, a log excerpt, a diff and a port list — so a status overview reads at a glance.
@MainActor
enum DeckhandCatalog {
    static func make(openURLHandler: (any OpenURLHandler)?) -> Catalog<ComponentImplementation> {
        let basic = BasicCatalogImplementation.makeCatalog(version: .v10, openURLHandler: openURLHandler)
        return Catalog(
            id: A2UI.deckhandCatalogID,
            protocolVersion: basic.protocolVersion,
            components: Array(basic.components.values) + [metricTile, serviceRow, logExcerpt, diffBlock, portList],
            functions: Array(basic.functions.values))
    }

    /// A permissive schema: the properties are named, values may be literals or data bindings.
    static func schema(_ name: String, properties: [String], required: [String], typed: [String: String] = [:]) -> Schema {
        let props = (["id", "weight", "@accessibility"] + properties).map { "\"\($0)\": \(typed[$0] ?? "{}")" }.joined(separator: ", ")
        let req = (["id", "component"] + required).map { "\"\($0)\"" }.joined(separator: ", ")
        return try! Schema(instance: #"{"type": "object", "properties": {"component": {"const": "\#(name)"}, \#(props)}, "required": [\#(req)]}"#)
    }

    static let metricTile = ComponentImplementation(name: "MetricTile",
        schema: schema("MetricTile", properties: ["label", "value", "unit", "trend", "status", "detail"], required: ["label", "value"])) { node in
        MetricTileView(node: node)
    }
    static let serviceRow = ComponentImplementation(name: "ServiceRow",
        schema: schema("ServiceRow", properties: ["name", "state", "detail"], required: ["name", "state"])) { node in
        ServiceRowView(node: node)
    }
    static let logExcerpt = ComponentImplementation(name: "LogExcerpt",
        schema: schema("LogExcerpt", properties: ["text", "title"], required: ["text"])) { node in
        LogExcerptView(node: node)
    }
    static let diffBlock = ComponentImplementation(name: "DiffBlock",
        schema: schema("DiffBlock", properties: ["text", "title"], required: ["text"])) { node in
        DiffBlockView(node: node)
    }
    static let portList = ComponentImplementation(name: "PortList",
        schema: schema("PortList", properties: ["ports"], required: ["ports"], typed: [
            "ports": #"{"type": "array", "items": {"type": "object", "properties": {"port": {}, "process": {}, "address": {}}}}"#,
        ])) { node in
        PortListView(node: node)
    }
}

// MARK: - Views

private func statusColor(_ s: String?) -> Color {
    switch s?.lowercased() {
    case "critical", "failed", "error", "down": Theme.bad
    case "warning", "degraded", "starting", "activating": Theme.warn
    case "ok", "running", "active", "up", "healthy": Theme.ok
    default: .secondary
    }
}

private struct MetricTileView: View {
    let node: Node
    var body: some View {
        let label = node.string(for: "label") ?? ""
        let value = node.string(for: "value") ?? node.double(for: "value").map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—"
        let unit = node.string(for: "unit") ?? ""
        let trend = node.string(for: "trend")
        let status = node.string(for: "status")
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(statusColor(status)).frame(width: 7, height: 7).opacity(status == nil ? 0 : 1)
                Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title2.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                Text(unit).font(.subheadline).foregroundStyle(.secondary)
                if let trend, let symbol = ["up": "arrow.up.right", "down": "arrow.down.right", "flat": "arrow.right"][trend.lowercased()] {
                    Image(systemName: symbol).font(.caption.weight(.bold)).foregroundStyle(.secondary).accessibilityLabel(trend)
                }
            }
            if let d = node.string(for: "detail") { Text(d).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(status == nil ? Theme.hairline : statusColor(status).opacity(0.45)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value) \(unit)\(status.map { ", \($0)" } ?? "")")
    }
}

private struct ServiceRowView: View {
    let node: Node
    var body: some View {
        let name = node.string(for: "name") ?? ""
        let state = node.string(for: "state") ?? ""
        HStack(spacing: 10) {
            Circle().fill(statusColor(state)).frame(width: 9, height: 9)
            Text(name).font(Theme.mono).lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(state).font(.caption.weight(.semibold)).foregroundStyle(statusColor(state))
                if let d = node.string(for: "detail") { Text(d).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(state)\(node.string(for: "detail").map { ", \($0)" } ?? "")")
    }
}

private struct LogExcerptView: View {
    let node: Node
    var body: some View {
        let lines = (node.string(for: "text") ?? "").split(separator: "\n", omittingEmptySubsequences: false).prefix(80).map(String.init)
        VStack(alignment: .leading, spacing: 4) {
            if let t = node.string(for: "title") { Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        Text(l.isEmpty ? " " : l).font(Theme.monoSmall).foregroundStyle(color(l)).fixedSize()
                    }
                }
                .padding(10)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline))
            .textSelection(.enabled)
        }
    }

    private func color(_ l: String) -> Color {
        let u = l.uppercased()
        if u.contains("ERROR") || u.contains("CRIT") || u.contains("FATAL") || u.contains("EMERG") || u.contains("PANIC") { return Theme.bad }
        if u.contains("WARN") { return Theme.warn }
        if u.contains("DEBUG") { return .secondary }
        return .primary
    }
}

private struct DiffBlockView: View {
    let node: Node
    var body: some View {
        let lines = (node.string(for: "text") ?? "").split(separator: "\n", omittingEmptySubsequences: false).prefix(200).map(String.init)
        VStack(alignment: .leading, spacing: 4) {
            if let t = node.string(for: "title") { Text(t).font(Theme.monoSmall.weight(.semibold)).foregroundStyle(.secondary) }
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        Text(l.isEmpty ? " " : l).font(Theme.monoSmall)
                            .foregroundStyle(l.hasPrefix("@@") ? Theme.accent : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(l.hasPrefix("+") && !l.hasPrefix("+++") ? Color.green.opacity(0.14)
                                        : l.hasPrefix("-") && !l.hasPrefix("---") ? Color.red.opacity(0.14) : .clear)
                    }
                }
                .padding(.vertical, 6)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline))
        }
    }
}

private struct PortListView: View {
    let node: Node
    private struct Port: Hashable { var port: String; var process: String; var address: String }

    /// The list as resolved values (bound to the data model) or as the literal JSON the agent sent.
    private var ports: [Port] {
        if let raw = node.jsonValue(for: "ports")?.arrayValue {
            return raw.compactMap { item in
                guard let o = item.dictionaryValue else { return nil }
                let port = o["port"]?.stringValue ?? o["port"]?.intValue.map(String.init) ?? ""
                return port.isEmpty ? nil : Port(port: port, process: o["process"]?.stringValue ?? "", address: o["address"]?.stringValue ?? "")
            }
        }
        return (node.array(for: "ports") ?? []).compactMap { item in
            guard let d = item as? ResolvedDictionary else { return nil }
            let port = d.string(for: "port") ?? d.int(for: "port").map(String.init) ?? ""
            return port.isEmpty ? nil : Port(port: port, process: d.string(for: "process") ?? "", address: d.string(for: "address") ?? "")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(ports.enumerated()), id: \.offset) { i, p in
                AdaptiveStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Text(p.port).font(Theme.mono.weight(.semibold)).fixedSize().frame(minWidth: 64, alignment: .leading)
                        Text(p.process).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(p.address).font(.caption.monospaced()).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(p.address.hasPrefix("127.") || p.address == "::1" ? Color.secondary : Theme.warn)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                if i < ports.count - 1 { Divider() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline))
    }
}
