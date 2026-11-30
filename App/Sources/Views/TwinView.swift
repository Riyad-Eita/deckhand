import DeckhandCore
import SwiftUI

/// Docker → container → Rehearse on a twin: the change runs on a disposable copy first; only a change that worked
/// can be applied to the real service.
struct TwinView: View {
    let server: Server
    let container: String
    let image: String
    @State var port: String
    private var connections: Connections { .shared }

    @State private var commands = ""
    @State private var goal = ""
    @State private var path = "/"
    @State private var phase: Phase = .idle
    @State private var result = Twin.Result()
    @State private var applied: String?
    @State private var confirmApply = false
    @State private var writing = false
    @State private var error: String?
    @State private var twinID: String?

    enum Phase: Equatable { case idle, cloning, changing, checking, cleaning, done }

    var body: some View {
        List {
            if let error { ProblemView(message: error, compact: true) }
            Section {
                TextField("What should change? e.g. raise client_max_body_size to 50m", text: $goal, axis: .vertical).lineLimit(1...3)
                Button {
                    Task { await askAgent() }
                } label: { HStack { Label("Let the agent write the change", systemImage: "sparkles"); Spacer(); if writing { ProgressView() } } }
                    .disabled(goal.isEmpty || writing || !AppSettings.shared.isConfigured)
                TextField("Commands to run inside the container", text: $commands, axis: .vertical)
                    .font(Theme.mono).lineLimit(3...10)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("twin.commands")
            } header: { Text("The change") } footer: {
                Text("Runs with sh inside the container, like docker exec. Changes to the image itself (a new tag) aren't rehearsed here.")
            }
            Section {
                LabeledContent("Port inside the container") {
                    TextField("none", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                }
                LabeledContent("Path") {
                    TextField("/", text: $path).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().frame(maxWidth: 180)
                }
            } header: { Text("Health check") } footer: {
                Text("After the change the twin must still run without restarting and, with a port, answer HTTP with a 2xx or 3xx status.")
            }
            Section {
                Button { Task { await rehearse() } } label: {
                    HStack { Label("Rehearse on a twin", systemImage: "square.on.square.dashed"); Spacer(); if phase != .idle && phase != .done { ProgressView() } }
                }
                .disabled(commands.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (phase != .idle && phase != .done))
                .accessibilityIdentifier("twin.rehearse")
                if phase != .idle && phase != .done { Text(phaseText).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("A copy of \(container) — same image, settings and a copy of its volumes — starts in an isolated network on this server with no published ports and no internet. It's removed again right after the checks.")
            }
            if phase == .done { resultCard }
        }
        .navigationTitle("Rehearse a change")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { removeTwin() }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.environment["DECKHAND_SEED_TWIN"] == "1", phase == .idle else { return }
            goal = "Allow uploads up to 50 MB"
            commands = "sed -i 's/client_max_body_size .*/client_max_body_size 50m;/' /etc/nginx/conf.d/default.conf\nnginx -t && nginx -s reload"
        }
        #endif
        .confirmationDialog("Apply the change to \(container)?", isPresented: $confirmApply, titleVisibility: .visible) {
            Button("Apply to the real service", role: .destructive) { Task { await apply() } }
        } message: {
            Text("The same commands run in the real container now. They worked on the twin. Changes outside its volumes are lost when the container is recreated — put lasting changes into the image or compose file too.")
        }
    }

    private var phaseText: String {
        switch phase {
        case .cloning: String(localized: "Making the twin and copying its volumes…")
        case .changing: String(localized: "Running the change on the twin…")
        case .checking: String(localized: "Checking the twin…")
        case .cleaning: String(localized: "Removing the twin…")
        default: ""
        }
    }

    @ViewBuilder private var resultCard: some View {
        Section {
            Label(result.passed ? "The change worked on the twin" : "The change didn't work on the twin",
                  systemImage: result.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                .foregroundStyle(result.passed ? .green : .red).font(.headline)
                .accessibilityIdentifier("twin.verdict")
            if let e = result.error { Text(e).font(.footnote).foregroundStyle(.red) }
            LabeledContent("Change", value: result.changeExit.map { $0 == 0 ? String(localized: "exit 0") : String(localized: "exit \($0)") } ?? "—")
            LabeledContent("Still running", value: result.running ? String(localized: "Yes") : String(localized: "No"))
            if let h = result.http { LabeledContent("HTTP", value: h == 0 ? String(localized: "No answer") : String(h)) }
            if let cpu = result.cpu, let mem = result.memory { LabeledContent("Twin used", value: "\(cpu) CPU · \(mem)") }
            if !result.copiedVolumes.isEmpty { LabeledContent("Copied volumes", value: result.copiedVolumes.joined(separator: ", ")) }
            if !result.changeOutput.isEmpty {
                Text(result.changeOutput).font(Theme.monoSmall).foregroundStyle(.secondary).lineLimit(12).textSelection(.enabled)
            }
            Label("The twin and its copied data are removed.", systemImage: "trash").font(.footnote).foregroundStyle(.secondary)
        } header: { Text("Result") }
        Section {
            Button("Apply to the real service") { confirmApply = true }
                .disabled(!result.passed || applied != nil)
                .accessibilityIdentifier("twin.apply")
            if let applied { Text(applied).font(Theme.monoSmall).foregroundStyle(.secondary).textSelection(.enabled) }
        } footer: {
            if !result.passed { Text("Only a change that worked on the twin can be applied.") }
        }
    }

    private func sh(_ cmd: String?) async throws -> String {
        guard let cmd else { throw TwinFailure(String(localized: "That container name or check can't be used.")) }
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECKHAND_SEED_TWIN"] == "1" { return TwinDemo.answer(cmd) }
        #endif
        let conn = try await connections.connection(for: server)
        return try await conn.run(cmd, timeout: .seconds(600)).stdout
    }

    private func rehearse() async {
        error = nil; applied = nil
        result = Twin.Result()
        let id = Twin.makeID()
        twinID = id
        do {
            phase = .cloning
            Twin.merge(try await sh(Twin.createCommand(container: container, id: id)), into: &result)
            if result.created {
                phase = .changing
                let out = try await sh(Twin.execCommand(in: Twin.twinName(id), commands: commands))
                Twin.merge(out, into: &result)
                result.changeOutput = Twin.execOutput(out)
                phase = .checking
                let check = Twin.Check(port: Int(port), path: path.isEmpty ? "/" : path)
                Twin.merge(try await sh(Twin.checkCommand(container: container, id: id, check: check)), into: &result)
            }
            phase = .cleaning
            _ = try? await sh(Twin.removeCommand(container: container, id: id))
            twinID = nil
        } catch {
            self.error = error.localizedDescription
        }
        phase = .done
    }

    private func apply() async {
        do {
            let out = try await sh(Twin.execCommand(in: container, commands: commands))
            var r = Twin.Result(); Twin.merge(out, into: &r)
            applied = (r.changeExit == 0 ? String(localized: "Applied.") : String(localized: "Exit \(r.changeExit ?? -1).")) + "\n" + Twin.execOutput(out)
        } catch { self.error = error.localizedDescription }
    }

    private func removeTwin() {
        guard let id = twinID else { return }
        twinID = nil
        let c = container
        Task { _ = try? await sh(Twin.removeCommand(container: c, id: id)) }
    }

    /// The user's model turns the goal into shell commands for this image (only commands, no prose).
    private func askAgent() async {
        writing = true
        defer { writing = false }
        let system = """
            You write the shell commands that make one change inside a running Docker container. The container's image is \
            \(image). Answer with the commands only (POSIX sh, one per line, no explanations, no code fences). Use only \
            tools that exist in that image. Prefer checking the configuration after changing it (e.g. nginx -t). Never \
            delete data.
            """
        do {
            let reply = try await AppProviders.make(AppSettings.shared.providerConfig).complete(system: system, prompt: goal, maxTokens: 600)
            commands = reply.replacingOccurrences(of: "```sh", with: "").replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { self.error = error.localizedDescription }
    }
}

private struct TwinFailure: LocalizedError { let m: String; init(_ m: String) { self.m = m }; var errorDescription: String? { m } }

#if DEBUG
/// DECKHAND_SEED_TWIN=1: answers like a Docker host where the rehearsal works (no server).
enum TwinDemo {
    static func answer(_ cmd: String) -> String {
        if cmd.contains("docker exec") { return "nginx: the configuration file /etc/nginx/nginx.conf syntax is ok\n@@exit 0" }
        if cmd.contains(" create ") || cmd.contains("'create'") { return "@@copied [\"shop_html\"]\n@@created deckhand-twin-demo" }
        if cmd.contains("'check'") { return "@@running yes\n@@restarts 0\n@@http 200\n@@cpu 0.02%\n@@mem 4.1MiB" }
        return "@@removed ok"
    }
}
#endif
