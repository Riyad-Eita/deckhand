import DeckhandCore
import SwiftUI

/// Health of one server at a glance; refreshes every few seconds while visible.
struct ServerDashboardView: View {
    let server: Server
    /// Opens the terminal with a command (e.g. something that needs a sudo password).
    var runInTerminal: (String) -> Void = { _ in }
    @Environment(\.dynamicTypeSize) private var typeSize
    private var connections: Connections { .shared }
    @State private var stats: ServerStats?
    @State private var error: String?
    @State private var updated: Date?
    @State private var investigatePrompt: String?
    @State private var isMac = false

    #if DEBUG
    @State private var seedTeam = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "team"
    @State private var seedBackground = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "background"
    @State private var seedBrowser = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "browser"
    @State private var seedDNS = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "dns"
    @State private var seedPrivateSSH = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "privateSSH"
    @State private var seedInbox = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "githubInbox"
    @State private var seedWebhooks = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "webhooks"
    @State private var seedHomeLab = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "homelab"
    @State private var seedSimulators = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "simulators"
    @State private var seedTwin = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "twin"
    @State private var seedFourEyes = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "fourEyes"
    @State private var seedAudit = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "audit"
    @State private var seedPreviews = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "previews"
    @State private var seedUptime = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "uptime"
    @State private var seedConflict = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "conflict"
    @State private var seedSessions = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "sessions"
    @State private var seedSkills = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "skills"
    @State private var seedPRs = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "pullRequests"
    @State private var seedActions = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "actions"
    @State private var seedProcesses = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "processes"
    @State private var seedLogs = ProcessInfo.processInfo.environment["DECKHAND_SEED_SCREEN"] == "logs"
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let stats {
                    if !stats.warningList.isEmpty {
                        WarningsCard(warnings: stats.warningList) { warning in
                            investigatePrompt = ("On this server: \(warning). Find out what causes it and suggest safe fixes, biggest win first. Don't change anything yet — ask me before you do.")
                        }
                    }
                    LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())]
                              : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        MetricCard(title: "CPU", value: percent(stats.cpu), detail: String(localized: "\(stats.cores) cores"), fraction: stats.cpu)
                        MetricCard(
                            title: "Memory", value: percent(stats.memUsedFraction),
                            detail: String(localized: "\(ByteFormat.kb(stats.memTotalKB - stats.memAvailableKB)) of \(ByteFormat.kb(stats.memTotalKB))"),
                            fraction: stats.memUsedFraction)
                        MetricCard(
                            title: "Load", value: String(format: "%.2f", stats.load.0),
                            detail: String(format: "5m %.2f · 15m %.2f", stats.load.1, stats.load.2),
                            fraction: stats.cores > 0 ? min(1, stats.load.0 / Double(stats.cores)) : 0)
                        MetricCard(title: "Uptime", value: ByteFormat.duration(stats.uptime), detail: String(localized: "since last boot"), fraction: nil)
                    }
                    if isMac { macCard }
                    VStack(spacing: 0) {
                        NavigationLink {
                            FilesView(server: server, runInTerminal: runInTerminal)
                        } label: {
                            ManageRow(title: "Files", subtitle: "Browse, rename and delete; hand a folder to the agent", symbol: "folder")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.files")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            EnvVaultView(server: server)
                        } label: {
                            ManageRow(title: "Environment files", subtitle: ".env secrets kept on your \(Device.name), with history", symbol: "key.viewfinder")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.vault")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            ProcessesView(server: server)
                        } label: {
                            ManageRow(title: "Processes", subtitle: "What uses CPU and memory; end stuck processes", symbol: "cpu")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.processes")
                        if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                PackageUpdatesView(server: server)
                            } label: {
                                ManageRow(title: "Updates", subtitle: "Waiting packages, security first; restart hint", symbol: "arrow.down.circle")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.updates")
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                ServicesView(server: server)
                            } label: {
                                ManageRow(title: "Services", subtitle: "systemd: status, restart, logs", symbol: "gearshape.2")
                            }
                            .buttonStyle(.plain)
                        }
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            LogsView(server: server)
                        } label: {
                            ManageRow(title: "Logs", subtitle: isMac ? "Log files: follow, search, explain" : "Journal and log files: follow, search, explain",
                                      symbol: "text.alignleft")
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            DockerView(server: server)
                        } label: {
                            ManageRow(title: "Docker", subtitle: "Containers, logs and compose stacks", symbol: "shippingbox")
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            GitReposView(server: server)
                        } label: {
                            ManageRow(title: "Git", subtitle: "Status, diffs, commits, branches, pull and push", symbol: "arrow.triangle.branch")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.git")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            WebAppsView(server: server)
                        } label: {
                            ManageRow(title: "Web apps", subtitle: "Open apps running on the server, even localhost ones", symbol: "safari")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.webApps")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            DeploysView(server: server)
                        } label: {
                            ManageRow(title: "Deploys", subtitle: "From Git to this server; auto-deploy, rollback, logs", symbol: "shippingbox.and.arrow.backward")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.deploys")
                        if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                DomainsView(server: server)
                            } label: {
                                ManageRow(title: "Domains", subtitle: "Point a domain at a service, with HTTPS", symbol: "globe")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.domains")
                        }
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            DNSView(server: server)
                        } label: {
                            ManageRow(title: "DNS", subtitle: "Records at Cloudflare: add, change, delete, with checks", symbol: "globe")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.dns")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            ExpiryView(server: server)
                        } label: {
                            ManageRow(title: "Certificates and domains", subtitle: "A push before one expires", symbol: "calendar.badge.exclamationmark")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.expiry")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            CronWatchView(server: server)
                        } label: {
                            ManageRow(title: "Scheduled jobs", subtitle: "Cron and timers in plain words; a push when one fails", symbol: "clock.badge.checkmark")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.cron")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            NetworkToolsView(server: server)
                        } label: {
                            ManageRow(title: "Network tools", subtitle: "Ping, traceroute, DNS, ports, HTTP", symbol: "network")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.network")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            AppInstallsView(server: server)
                        } label: {
                            ManageRow(title: "Install apps", subtitle: "n8n, Nextcloud, Uptime Kuma, Postgres … in one tap", symbol: "square.grid.2x2")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.apps")
                        if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                LocalModelView(server: server)
                            } label: {
                                ManageRow(title: "Your own AI model", subtitle: "Ollama with a model that fits, private to you", symbol: "cpu")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.localModel")
                        }
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            BrowserSetupView(server: server)
                        } label: {
                            ManageRow(title: "Browser for the agent", subtitle: "A headless browser on the server: open pages, fill forms, take screenshots", symbol: "macwindow.on.rectangle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.browser")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            SkillsView(server: server)
                        } label: {
                            ManageRow(title: "Skills", subtitle: "Instructions the agents follow: write or import once, use in Claude Code, Codex and your own key", symbol: "book.pages")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.skills")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            PullRequestsView(server: server)
                        } label: {
                            ManageRow(title: "Pull requests", subtitle: "Review, approve and merge on GitHub, with a summary and risk notes", symbol: "arrow.triangle.pull")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.pullRequests")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            PRPreviewsView(server: server)
                        } label: {
                            ManageRow(title: "Pull request previews", subtitle: "Every open pull request running on this server, rebuilt on push, removed when it closes", symbol: "eye.square")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.previews")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            GitHubInboxView(server: server)
                        } label: {
                            ManageRow(title: "GitHub inbox", subtitle: "Notifications by repository; hand an issue to an agent", symbol: "tray")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.githubInbox")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            WebhookInspectorView(server: server)
                        } label: {
                            ManageRow(title: "Webhook inspector", subtitle: "A temporary URL on this server: see requests live, replay them", symbol: "antenna.radiowaves.left.and.right")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.webhooks")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            ActionsView(server: server)
                        } label: {
                            ManageRow(title: "GitHub Actions", subtitle: "Start workflows, follow runs, see what failed and get a push", symbol: "play.circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.actions")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            DiskUsageView(server: server)
                        } label: {
                            ManageRow(title: "Disk usage", subtitle: "What takes the space, and what can go", symbol: "chart.pie")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.diskUsage")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            BackupsView(server: server)
                        } label: {
                            ManageRow(title: "Backups", subtitle: "Encrypted nightly backups with restic; browse and restore", symbol: "externaldrive.badge.timemachine")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.backups")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            DatabaseDumpsView(server: server)
                        } label: {
                            ManageRow(title: "Database dumps", subtitle: "Nightly dumps with a test restore", symbol: "cylinder.split.1x2")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.dbdumps")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            DatabaseBrowserView(server: server)
                        } label: {
                            ManageRow(title: "Databases", subtitle: "Tables, rows and SQL; Redis keys — over SSH", symbol: "tablecells")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.databases")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            HomeLabView(server: server)
                        } label: {
                            ManageRow(title: "Home lab", subtitle: "Proxmox VMs, Home Assistant, Synology — over this login", symbol: "house.lodge")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.homelab")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            UptimeView(server: server)
                        } label: {
                            ManageRow(title: "Uptime", subtitle: "Check sites and APIs every minute; push when one goes down", symbol: "waveform.path.ecg")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.uptime")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            ChangeHistoryView(server: server)
                        } label: {
                            ManageRow(title: "Change history", subtitle: "What changed on the server, and who changed it", symbol: "clock.arrow.circlepath")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.history")
                        if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                ServerXrayView(server: server)
                            } label: {
                                ManageRow(title: "Server X-ray", subtitle: "What runs here, how it fits together, and what's risky", symbol: "rectangle.and.text.magnifyingglass")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.xray")
                        }
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            ScheduledTasksView(server: server)
                        } label: {
                            ManageRow(title: "Scheduled agent tasks", subtitle: "Claude Code or Codex on a schedule, also while your phone is off", symbol: "calendar.badge.clock")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.schedules")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            InvestigationsView(server: server)
                        } label: {
                            ManageRow(title: "Auto-investigate", subtitle: "When something fails, the agent finds the cause and a fix by itself", symbol: "stethoscope")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.investigate")
                        Divider().padding(.leading, 58)
                        NavigationLink {
                            BackgroundTasksView(server: server)
                        } label: {
                            ManageRow(title: "Background tasks", subtitle: "Agent tasks that keep running without the app", symbol: "moon.stars")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dashboard.backgroundTasks")
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Theme.hairline))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Security").font(.headline).padding(.leading, 4)
                        VStack(spacing: 0) {
                            if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                                NavigationLink {
                                    SecurityAuditView(server: server)
                                } label: {
                                    ManageRow(title: "Security check-up", subtitle: "A score and a list of fixes, worst first", symbol: "checkmark.shield")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.audit")
                                if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                            }
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    MalwareScanView(server: server)
                                } label: {
                                    ManageRow(title: "Malware scans", subtitle: "Rootkits and known malware, weekly, explained", symbol: "ladybug")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.malware")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    HardeningProfilesView(preselected: server)
                                } label: {
                                    ManageRow(title: "Hardening profile", subtitle: "Web server, database or home lab preset, previewed first", symbol: "shield.lefthalf.filled")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.profiles")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    ProvisionView(server: server)
                                } label: {
                                    ManageRow(title: "Secure a fresh server", subtitle: "Admin user, key login, firewall and more in one go", symbol: "sparkles.rectangle.stack")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.provision")
                            }
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                ChangesView(server: server)
                            } label: {
                                ManageRow(title: "Change history", subtitle: "Every change with a backup, diff and rollback", symbol: "clock.arrow.circlepath")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.changes")
                            if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    SSHPortView(server: server)
                                } label: {
                                    ManageRow(title: "SSH port", subtitle: "Move SSH off port 22 without locking yourself out", symbol: "door.left.hand.closed")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.sshPort")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    PrivateSSHView(server: server)
                                } label: {
                                    ManageRow(title: "Private SSH", subtitle: "SSH only through Tailscale, closed to the internet", symbol: "point.3.connected.trianglepath.dotted")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.privateSSH")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    FirewallView(server: server)
                                } label: {
                                    ManageRow(title: "Firewall", subtitle: "Rules, presets and a check from outside", symbol: "flame")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.firewall")
                            }
                            Divider().padding(.leading, 58)
                            NavigationLink {
                                HouseRulesView(server: server)
                            } label: {
                                ManageRow(title: "House rules for agents", subtitle: "What Claude Code, Codex and your agent must never do", symbol: "hand.raised.square")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.rules")
                            if !isMac {   // Linux only: systemd, /proc, apt, ufw …
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    PanicView(server: server)
                                } label: {
                                    ManageRow(title: "Panic button", subtitle: "Think someone's in? Save evidence and lock it down", symbol: "light.beacon.max")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.panic")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    TripwireView(server: server)
                                } label: {
                                    ManageRow(title: "Tripwires", subtitle: "Decoy files that tell you when someone snoops", symbol: "sensor.tag.radiowaves.forward")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.tripwires")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    Fail2banView(server: server)
                                } label: {
                                    ManageRow(title: "Blocked logins", subtitle: "fail2ban: who's banned and why", symbol: "hand.raised")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.fail2ban")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    LoginAlertsView(server: server)
                                } label: {
                                    ManageRow(title: "Login alerts", subtitle: "A push for every SSH login you don't expect", symbol: "bell.badge")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.loginAlerts")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    TeamView(server: server)
                                } label: {
                                    ManageRow(title: "People", subtitle: "Invite someone with their own account and the rights you pick", symbol: "person.2")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.team")
                                Divider().padding(.leading, 58)
                                NavigationLink {
                                    FourEyesView(server: server)
                                } label: {
                                    ManageRow(title: "Four-eyes approvals", subtitle: "Risky steps wait for a second person to approve them on their own device", symbol: "person.2.badge.key")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dashboard.fourEyes")
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Theme.hairline))
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Disks").font(.headline)
                        ForEach(stats.disks) { disk in DiskRow(disk: disk) }
                    }
                    .padding(16)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Theme.hairline))
                    NavigationLink { MetricsHistoryView(server: server) } label: {
                        Label("Trends over the last 7 days", systemImage: "chart.xyaxis.line")
                            .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("dashboard.trends")
                    if let updated {
                        Text("Updated \(updated.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
                    }
                } else if isMac {
                    macCard
                } else if let error {
                    VStack(spacing: 14) {
                        ProblemView(message: error)
                        if server.isMac { MacAsleepHint() }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 80)
                } else {
                    ProgressView("Reading the server…").frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .refreshable { await refresh() }
        .investigate(on: server, prompt: $investigatePrompt)
        #if DEBUG
        .navigationDestination(isPresented: $seedTeam) { TeamView(server: server) }
        .navigationDestination(isPresented: $seedBackground) { BackgroundTasksView(server: server) }
        .navigationDestination(isPresented: $seedBrowser) { BrowserSetupView(server: server) }
        .navigationDestination(isPresented: $seedDNS) { DNSView(server: server) }
        .navigationDestination(isPresented: $seedPrivateSSH) { PrivateSSHView(server: server) }
        .navigationDestination(isPresented: $seedInbox) { GitHubInboxView(server: server) }
        .navigationDestination(isPresented: $seedWebhooks) { WebhookInspectorView(server: server) }
        .navigationDestination(isPresented: $seedHomeLab) { HomeLabView(server: server) }
        .navigationDestination(isPresented: $seedSimulators) { SimulatorsView(server: server) }
        .navigationDestination(isPresented: $seedPreviews) { PRPreviewsView(server: server) }
        .navigationDestination(isPresented: $seedFourEyes) { FourEyesView(server: server) }
        .navigationDestination(isPresented: $seedAudit) { AuditLogView(server: server) }
        .navigationDestination(isPresented: $seedTwin) {
            TwinView(server: server, container: "shop-web-1", image: "nginx:1.29-alpine", port: "80")
        }
        .navigationDestination(isPresented: $seedUptime) { UptimeView(server: server) }
        .navigationDestination(isPresented: $seedConflict) { MergeConflictView(server: server, repo: "~/web", path: "src/config.swift") {} }
        .navigationDestination(isPresented: $seedSkills) { SkillsView(server: server) }
        .navigationDestination(isPresented: $seedPRs) { PullRequestsView(server: server) }
        .navigationDestination(isPresented: $seedActions) { ActionsView(server: server) }
        .navigationDestination(isPresented: $seedProcesses) { ProcessesView(server: server) }
        .navigationDestination(isPresented: $seedLogs) { LogsView(server: server) }
        .navigationDestination(isPresented: $seedSessions) { CLISessionsView(server: server) { _ in } }
        #endif
    }

    /// A Mac with Remote Login: Xcode and control of the Mac, above the tools that work there.
    private var macCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("This server is a Mac", systemImage: "desktopcomputer").font(.headline).padding(16)
            Divider()
            NavigationLink { XcodeView(server: server) } label: {
                ManageRow(title: "Xcode", subtitle: "Build, test, archive and upload your apps", symbol: "hammer")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("dashboard.xcode")
            Divider().padding(.leading, 16)
            NavigationLink { MacControlView(server: server) } label: {
                ManageRow(title: "Control this Mac", subtitle: "Screen, Shortcuts, apps and links, clipboard, stay awake", symbol: "macwindow")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("dashboard.macControl")
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Theme.hairline))
    }

    private func percent(_ f: Double) -> String { "\(Int((f * 100).rounded())) %" }

    private func refresh() async {
        do {
            let conn = try await connections.connection(for: server)
            let r = try await conn.run(ServerStats.probeCommand, timeout: .seconds(15))
            guard let s = ServerStats.parse(r.stdout) else {
                if (try? await conn.run("uname -s", timeout: .seconds(10)).stdout.trimmingCharacters(in: .whitespacesAndNewlines)) == "Darwin" {
                    isMac = true
                    if !server.isMac { server.isMac = true }
                    return
                }
                throw ToolError.failed("This server doesn't look like Linux (no /proc).")
            }
            if s.isMac {
                isMac = true
                if !server.isMac { server.isMac = true }
            }
            stats = s
            error = nil
            updated = Date()
            WidgetSnapshots.record(server, s)
        } catch {
            if stats == nil { self.error = error.localizedDescription }
        }
    }
}

private struct MetricCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: LocalizedStringKey
    let value: String
    let detail: String
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).textCase(.uppercase).font(.caption2.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
            Text(value).font(.system(.title2, design: .rounded).weight(.semibold)).monospacedDigit()
            if let fraction { UsageBar(fraction: fraction) }
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).stroke(Theme.hairline))
        .accessibilityElement(children: .combine)
    }
}

private struct UsageBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(color).frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
    private var color: Color { fraction >= 0.9 ? .red : fraction >= 0.8 ? .orange : Theme.accent }
}

private struct DiskRow: View {
    let disk: ServerStats.Disk
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(disk.mount).font(Theme.mono)
                Spacer()
                Text("\(ByteFormat.kb(disk.availableKB)) free of \(ByteFormat.kb(disk.usedKB + disk.availableKB))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            UsageBar(fraction: disk.usedFraction)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WarningsCard: View {
    let warnings: [ServerStats.Warning]
    let investigate: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(warnings, id: \.self) { w in
                HStack {
                    Label(text(w), systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Investigate") { investigate(english(w)) }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
    private func text(_ w: ServerStats.Warning) -> String {
        switch w {
        case .diskFull(let mount, let percent): String(localized: "\(mount) is \(percent) % full")
        case .memoryLow: String(localized: "Memory is almost exhausted")
        case .loadHigh(let cores): String(localized: "Load is high for \(cores) cores")
        }
    }

    /// Prompts to the agent stay in English; the agent answers in the user's language anyway.
    private func english(_ w: ServerStats.Warning) -> String {
        switch w {
        case .diskFull(let m, let p): "\(m) is \(p) % full"
        case .memoryLow: "Memory is almost exhausted"
        case .loadHigh(let c): "Load is high for \(c) cores"
        }
    }
}

struct ManageRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let symbol: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accent)
                .frame(width: 32, height: 32).background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .contentShape(Rectangle())
    }
}
