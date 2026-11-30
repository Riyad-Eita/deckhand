import SwiftData
import SwiftUI

/// Settings → Files app: which servers show up in the iOS Files app.
struct FilesAppView: View {
    @Query(sort: \Server.createdAt) private var servers: [Server]
    private var sharing: FilesAppSharing { .shared }

    var body: some View {
        List {
            Section {
                if servers.isEmpty {
                    Text("Add a server first.").foregroundStyle(.secondary)
                }
                ForEach(servers) { server in
                    row(server)
                }
            } footer: {
                Text("Turned-on servers appear under Locations in the Files app, starting in your home folder. Open files in any app, save from any app, and drag files in to upload them. To do that without asking, the server's login is kept for the Files app on this \(Device.name) only and is removed when you turn the server off.")
            }
            if let error = sharing.lastError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle("Files app")
        .task { await sharing.refresh(servers: servers) }
    }

    @ViewBuilder
    private func row(_ server: Server) -> some View {
        let problem = FilesAppSharing.unsupported(server)
        let busy = sharing.working.contains(server.id)
        Toggle(isOn: Binding(
            get: { sharing.isShared(server) },
            set: { on in Task { await sharing.set(server, shared: on) } })
        ) {
            HStack {
                RowLabel(title: server.displayName, subtitle: problem ?? server.address) {
                    Image(systemName: server.isMac ? "laptopcomputer" : "server.rack").foregroundStyle(Theme.accent).frame(width: 26)
                }
                if busy { Spacer(); ProgressView() }
            }
        }
        .disabled(busy || problem != nil)
        .accessibilityIdentifier("filesApp.\(server.displayName)")
    }
}
