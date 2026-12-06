import DeckhandCore
import SwiftData
import SwiftUI

/// Saved machines to wake through a server on the same network.
@MainActor @Observable
final class WakeStore {
    static let shared = WakeStore()
    var devices: [WakeOnLAN.Device] = [] { didSet { save() } }
    private var loading = false
    private static var file: URL { URL.applicationSupportDirectory.appending(path: "wake-devices.json") }

    init() {
        loading = true
        #if DEBUG
        // UI tests start empty: an earlier test's entries made rows ambiguous.
        if ProcessInfo.processInfo.environment["DECKHAND_RESET"] == "1" { try? FileManager.default.removeItem(at: Self.file) }
        #endif
        #if DEBUG
        if let seed = ProcessInfo.processInfo.environment["DECKHAND_SEED_WAKE"], let list = try? JSONDecoder().decode([WakeOnLAN.Device].self, from: Data(seed.utf8)) {
            devices = list; loading = false; return
        }
        #endif
        if let data = try? Data(contentsOf: Self.file), let list = try? JSONDecoder().decode([WakeOnLAN.Device].self, from: data) { devices = list }
        loading = false
    }

    private func save() {
        guard !loading, let data = try? JSONEncoder().encode(devices) else { return }
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: [.atomic, .completeFileProtection])
    }
}

struct WakeOnLANView: View {
    @Query(sort: \Server.name) private var servers: [Server]
    @State private var store = WakeStore.shared
    @State private var state: [UUID: Status] = [:]
    @State private var editing: WakeOnLAN.Device?
    @State private var adding = false

    enum Status: Equatable { case checking, up, down, waking(Int), failed(String) }

    var body: some View {
        List {
            if store.devices.isEmpty {
                Section {
                    Text("Add a machine to wake it from here: a server on the same network sends the magic packet.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(store.devices) { d in
                    HStack(spacing: 12) {
                        dot(state[d.id])
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name).font(.body.weight(.medium))
                            Text(subtitle(d)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button(state[d.id] == .up ? "Awake" : "Wake") { Task { await wake(d) } }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(state[d.id] == .up || { if case .waking = state[d.id] { true } else { false } }())
                            .accessibilityIdentifier("wake.\(d.name)")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { editing = d }
                    .accessibilityElement(children: .contain)
                }
                .onDelete { store.devices.remove(atOffsets: $0) }
            } footer: {
                if !store.devices.isEmpty { Text("The machine needs Wake-on-LAN turned on in its BIOS or network settings.") }
            }
            Section {
                Button { adding = true } label: { Label("Add a machine", systemImage: "plus.circle.fill") }
                    .disabled(servers.isEmpty)
                    .accessibilityIdentifier("wake.add")
            }
        }
        .navigationTitle("Wake on LAN")
        .navigationBarTitleDisplayMode(.inline)
        .task { await checkAll() }
        .refreshable { await checkAll() }
        .appSheet(isPresented: $adding) { WakeDeviceEditor(device: nil, servers: servers) { new in store.devices.append(new); Task { await check(new) } } }
        .appSheet(item: $editing) { d in
            WakeDeviceEditor(device: d, servers: servers) { new in
                if let i = store.devices.firstIndex(where: { $0.id == new.id }) { store.devices[i] = new }
                Task { await check(new) }
            }
        }
    }

    private func subtitle(_ d: WakeOnLAN.Device) -> String {
        let via = servers.first { $0.id == d.via }?.displayName ?? String(localized: "server removed")
        switch state[d.id] {
        case .waking(let s)?: return String(localized: "Waking… \(s) s")
        case .failed(let m)?: return m
        default: return "\(d.mac) · " + String(localized: "via \(via)")
        }
    }

    @ViewBuilder private func dot(_ s: Status?) -> some View {
        switch s {
        case .up?: Circle().fill(.green).frame(width: 9, height: 9).accessibilityLabel("Awake")
        case .down?: Circle().fill(.secondary).frame(width: 9, height: 9).accessibilityLabel("Asleep or off")
        case .waking?, .checking?: ProgressView().controlSize(.mini)
        case .failed?: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
        case nil: Circle().fill(.clear).frame(width: 9, height: 9)
        }
    }

    private func run(_ cmd: String, on d: WakeOnLAN.Device) async throws -> String {
        guard let server = servers.first(where: { $0.id == d.via }) else { throw CLIError(String(localized: "The server for this machine was removed.")) }
        let conn = try await Connections.shared.connection(for: server)
        return try await conn.run(cmd, timeout: .seconds(15)).stdout
    }

    private func checkAll() async {
        await withTaskGroup(of: Void.self) { g in for d in store.devices { g.addTask { await check(d) } } }
    }

    private func check(_ d: WakeOnLAN.Device) async {
        guard let cmd = WakeOnLAN.checkCommand(d) else { return }
        if state[d.id] == nil { state[d.id] = .checking }
        do { state[d.id] = WakeOnLAN.isUp(try await run(cmd, on: d)) ? .up : .down }
        catch { state[d.id] = .failed(error.localizedDescription) }
    }

    private func wake(_ d: WakeOnLAN.Device) async {
        guard let send = WakeOnLAN.sendCommand(d), let cmd = WakeOnLAN.checkCommand(d) else { return }
        do {
            guard try await run(send, on: d).contains("@@sent") else { throw CLIError(String(localized: "The server couldn't send the packet (it needs python3).")) }
            let start = Date()
            while Date().timeIntervalSince(start) < 180 {
                state[d.id] = .waking(Int(Date().timeIntervalSince(start)))
                if WakeOnLAN.isUp(try await run(cmd, on: d)) { state[d.id] = .up; return }
                try await Task.sleep(for: .seconds(5))
            }
            state[d.id] = .failed(String(localized: "No answer after 3 minutes. Is Wake-on-LAN on, and is the server on the same network?"))
        } catch { state[d.id] = .failed(error.localizedDescription) }
    }
}

private struct WakeDeviceEditor: View {
    let device: WakeOnLAN.Device?
    let servers: [Server]
    let save: (WakeOnLAN.Device) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var mac = ""
    @State private var via: UUID?
    @State private var broadcast = "255.255.255.255"
    @State private var checkHost = ""
    @State private var checkPort = "22"

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && WakeOnLAN.normalize(mac) != nil && via != nil
            && !checkHost.isEmpty && Int(checkPort).map { (0...65535).contains($0) } == true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).accessibilityIdentifier("wake.name")
                    TextField("MAC address", text: $mac).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.body.monospaced()).accessibilityIdentifier("wake.mac")
                    if !mac.isEmpty && WakeOnLAN.normalize(mac) == nil {
                        Text("Six pairs of hex digits, like 3c:22:fb:01:9a:4e.").font(.footnote).foregroundStyle(.orange)
                    }
                }
                Section {
                    Picker("Send through", selection: $via) {
                        ForEach(servers) { Text($0.displayName).tag(Optional($0.id)) }
                    }
                    TextField("Broadcast address", text: $broadcast).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numbersAndPunctuation)
                } footer: { Text("A server on the same network as the machine, like a Raspberry Pi. 255.255.255.255 works on most networks; use your LAN's broadcast address (e.g. 192.168.1.255) if not.") }
                Section {
                    TextField("Host or IP", text: $checkHost).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("wake.host")
                    TextField("Port", text: $checkPort).keyboardType(.numberPad)
                } header: { Text("Awake when it answers") } footer: { Text("22 for SSH, 3389 for Remote Desktop, 445 for file sharing; 0 uses ping.") }
            }
            .navigationTitle(device == nil ? "Add a machine" : "Edit machine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let via, let m = WakeOnLAN.normalize(mac) else { return }
                        var d = device ?? WakeOnLAN.Device(name: "", mac: m, via: via, checkHost: "")
                        d.name = name.trimmingCharacters(in: .whitespaces); d.mac = m; d.via = via
                        d.broadcast = broadcast.trimmingCharacters(in: .whitespaces); d.checkHost = checkHost.trimmingCharacters(in: .whitespaces)
                        d.checkPort = Int(checkPort) ?? 22
                        save(d); dismiss()
                    }
                    .disabled(!valid).accessibilityIdentifier("wake.save")
                }
            }
            .onAppear {
                if let d = device { name = d.name; mac = d.mac; via = d.via; broadcast = d.broadcast; checkHost = d.checkHost; checkPort = String(d.checkPort) }
                else { via = servers.first?.id }
            }
        }
    }
}
