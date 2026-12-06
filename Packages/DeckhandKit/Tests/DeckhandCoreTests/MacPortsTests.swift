import DeckhandCore
import Foundation
import Testing

/// Listening ports on a Mac as a server: `lsof`, since there's no `ss` and no /proc.
struct MacPortsTests {
    @Test func parsesLsof() {
        let ports = ListeningPorts.parse("""
        COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        node       4242 me     23u  IPv4 0x2f2eb1039937fa6e      0t0  TCP 127.0.0.1:3000 (LISTEN)
        node       4242 me     24u  IPv6 0xbf88dc4debd9eca7      0t0  TCP [::1]:3000 (LISTEN)
        Python     5150 me      3u  IPv4 0x2f2eb1039937fa6f      0t0  TCP *:8000 (LISTEN)
        """)
        #expect(ports.map(\.port) == [3000, 8000])
        #expect(ports[0].localOnly && ports[0].process == "node")
        #expect(!ports[1].localOnly && ports[1].process == "Python")
    }

    #if os(macOS)
    @Test func findsAPortOnThisMac() async throws {
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        let port = Int.random(in: 40_000...50_000)
        server.arguments = ["-l", "127.0.0.1", "\(port)"]
        try server.run()
        defer { server.terminate() }
        try await Task.sleep(for: .milliseconds(500))
        let r = try await LocalShell().run(ListeningPorts.command, timeout: .seconds(30))
        let found = ListeningPorts.parse(r.stdout).first { $0.port == port }
        #expect(found?.localOnly == true && found?.process == "nc", "\(r.stdout)")
    }
    #endif
}
