import DeckhandCore
import SwiftUI

/// Model and effort for a Claude Code / Codex task, in the chat header (applies from the next message on) — plus
/// "Continue on a computer" and "Repeat on a schedule".
struct CLIModelMenu: View {
    @Bindable var thread: ChatThread
    let server: Server
    let cli: ServerCLI

    private var connections: Connections { .shared }
    private var settings: AppSettings { .shared }
    @State private var codexModels: [CLIModel] = AppSettings.shared.codexModels
    @State private var handingOff = false
    @State private var scheduling = false

    private var models: [CLIModel] {
        switch cli {
        case .codex: codexModels
        case .claudeCode: CLIModels.claude
        case .gemini: CLIModels.gemini
        case .opencode, .antigravity, .aider: []
        }
    }

    var body: some View {
        Menu {
            Picker(selection: $thread.cliModel) {
                Text(defaultLabel(model: true)).tag(String?.none)
                ForEach(models) { m in
                    Text(m.name).tag(String?.some(m.id))
                }
            } label: {
                Label("Model", systemImage: "cpu")
            }
            .pickerStyle(.menu)
            if !efforts.isEmpty {
            Picker(selection: $thread.cliEffort) {
                Text(defaultLabel(model: false)).tag(String?.none)
                ForEach(efforts, id: \.self) { e in
                    Text(CLIModelMenu.effortName(e)).tag(String?.some(e))
                }
            } label: {
                Label("Effort", systemImage: "gauge.with.dots.needle.67percent")
            }
            .pickerStyle(.menu)
            }
            Divider()
            Button { handingOff = true } label: { Label("Continue on a Computer…", systemImage: "laptopcomputer.and.arrow.down") }
                .accessibilityIdentifier("chat.handoff")
            Button { scheduling = true } label: { Label("Repeat on a Schedule…", systemImage: "calendar.badge.clock") }
                .accessibilityIdentifier("chat.schedule")
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .appSheet(isPresented: $handingOff) { HandOffSheet(thread: thread, server: server, cli: cli) }
        .appSheet(isPresented: $scheduling) {
            ScheduleEditorSheet(
                server: server, original: nil,
                prefill: (name: thread.title, prompt: thread.messages.first { $0.role == .user }?.text ?? "", cli: cli, directory: thread.workingDirectory)
            ) { s in
                Task {
                    guard let conn = try? await connections.connection(for: server) else { return }
                    _ = try? await conn.run(AgentSchedules.saveCommand(s), timeout: .seconds(30))
                }
            }
        }
        .accessibilityLabel("Model and Effort")
        .accessibilityIdentifier("chat.modelMenu")
        .task { if cli == .codex { await loadCodexModels() } }
    }

    private var efforts: [String] {
        if cli == .gemini || cli == .opencode || cli == .aider { return [] }
        if cli == .antigravity { return CLIModels.claudeEfforts }
        let chosen = thread.cliModel ?? (cli == .codex ? settings.codexModel : settings.claudeModel)
        if let m = models.first(where: { $0.id == chosen }), !m.efforts.isEmpty { return m.efforts }
        let all = cli == .codex ? codexModels.flatMap(\.efforts) : CLIModels.claudeEfforts
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    private func defaultLabel(model: Bool) -> String {
        let value = switch (cli, model) {
        case (.codex, true): settings.codexModel
        case (.codex, false): settings.codexEffort
        case (.claudeCode, true): settings.claudeModel
        case (.claudeCode, false): settings.claudeEffort
        case (.gemini, true): settings.geminiModel
        case (.gemini, false): ""
        case (.opencode, true): settings.opencodeModel
        case (.opencode, false): ""
        case (.antigravity, true): settings.antigravityModel
        case (.antigravity, false): settings.antigravityEffort
        case (.aider, true): settings.aiderModel
        case (.aider, false): ""
        }
        guard !value.isEmpty else { return String(localized: "Default (server setting)") }
        let name = model ? (models.first { $0.id == value }?.name ?? value) : CLIModelMenu.effortName(value)
        return String(localized: "Default (\(name))")
    }

    private func loadCodexModels() async {
        guard let conn = try? await connections.connection(for: server),
              let r = try? await conn.run(CLIModels.codexCommand, timeout: .seconds(30)) else { return }
        let list = CLIModels.parseCodex(r.stdout)
        guard !list.isEmpty else { return }
        codexModels = list
        settings.codexModels = list
    }

    static func effortName(_ effort: String) -> String {
        switch effort {
        case "low": String(localized: "Low")
        case "medium": String(localized: "Medium")
        case "high": String(localized: "High")
        case "xhigh": String(localized: "Extra high")
        case "max": String(localized: "Max")
        case "ultra": String(localized: "Ultra")
        default: effort
        }
    }

    /// "Opus · High" for the header, or nil when everything is on default.
    static func summary(cli: ServerCLI, thread: ChatThread, settings: AppSettings) -> String? {
        let o = settings.cliOptions(for: cli, thread: thread)
        let models: [CLIModel] = switch cli {
        case .codex: settings.codexModels
        case .claudeCode: CLIModels.claude
        case .gemini: CLIModels.gemini
        case .opencode, .antigravity, .aider: []
        }
        let name = o.model.map { id in models.first { $0.id == id }?.name ?? id }
        let parts = [name, o.effort.map(effortName)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Default model and effort for each server CLI.
struct CLIDefaultsSection: View {
    private var settings: AppSettings { .shared }

    var body: some View {
        @Bindable var settings = settings
        Picker("Claude Code model", selection: $settings.claudeModel) {
            Text("Server setting").tag("")
            ForEach(CLIModels.claude) { Text($0.name).tag($0.id) }
        }
        Picker("Claude Code effort", selection: $settings.claudeEffort) {
            Text("Server setting").tag("")
            ForEach(CLIModels.claudeEfforts, id: \.self) { Text(CLIModelMenu.effortName($0)).tag($0) }
        }
        Picker("Codex model", selection: $settings.codexModel) {
            Text("Server setting").tag("")
            ForEach(settings.codexModels) { Text($0.name).tag($0.id) }
            if !settings.codexModel.isEmpty && !settings.codexModels.contains(where: { $0.id == settings.codexModel }) {
                Text(settings.codexModel).tag(settings.codexModel)
            }
        }
        Picker("Codex effort", selection: $settings.codexEffort) {
            Text("Server setting").tag("")
            ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text(CLIModelMenu.effortName($0)).tag($0) }
        }
    }
}
