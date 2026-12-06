import Foundation
import Testing
@testable import DeckhandCore

/// The MySQL root password of a container never goes on a command line (container processes show up in `ps` on the
/// host for every account): it is handed over in a private option file that is removed afterwards.
struct MySQLPasswordTests {
    private let secret = "s3cret pass"

    @Test func noCommandPutsThePasswordInArguments() {
        let db = DatabaseDumps.Database(engine: .mysql, location: "docker:db", name: "blog")
        let commands = [
            DatabaseDumps.discoverCommand,
            DatabaseBrowser.sqlCommand(db, "select 1"),
        ]
        for c in commands {
            #expect(!c.contains("-p\""), "password as an argument: \(c)")
            #expect(!c.contains("mysqlRootInContainer"), "interpolation left in: \(c)")
        }
        #expect(DatabaseDumps.discoverCommand.contains("--defaults-extra-file"))
    }

    /// Runs the container part with a stand-in `mysql` that reports its arguments and the option file it was given.
    @Test func passwordGoesThroughAPrivateFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("my-\(UUID().uuidString)")
        let bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = bin.appendingPathComponent("mysql")
        try """
        #!/bin/sh
        f="${1#--defaults-extra-file=}"
        echo "ARGS $*"
        echo "MODE $(stat -f %Lp "$f" 2>/dev/null || stat -c %a "$f")"
        echo "FILE $(cat "$f" | tr '\\n' '|')"
        echo "$f" > "\(dir.path)/path"
        exit 3
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", DatabaseDumps.mysqlRootInContainer("mysql", "-B"), "sh", "blog"]
        p.environment = ["PATH": "\(bin.path):/usr/bin:/bin", "MARIADB_ROOT_PASSWORD": secret, "TMPDIR": dir.path]
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        try p.run(); p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        #expect(p.terminationStatus == 3, "exit code is passed on")
        let args = text.split(separator: "\n").first { $0.hasPrefix("ARGS ") } ?? ""
        #expect(args.contains("-uroot -B blog"))
        #expect(!args.contains(secret))
        #expect(text.contains("MODE 600"))
        #expect(text.contains("FILE [client]|password=\(secret)|"))
        let used = try String(contentsOf: dir.appendingPathComponent("path"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!FileManager.default.fileExists(atPath: used), "option file removed")
    }
}
