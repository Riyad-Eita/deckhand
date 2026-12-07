import Foundation

/// The iOS simulators on a Mac server: list them, boot one, and take a screenshot to look at on the phone or hand
/// to the agent.
public enum Simulators {
    public struct Device: Sendable, Hashable, Identifiable {
        public var udid: String
        public var name: String
        /// "iOS 27.2"
        public var runtime: String
        public var booted: Bool
        public var id: String { udid }
        public init(udid: String, name: String, runtime: String, booted: Bool) {
            self.udid = udid; self.name = name; self.runtime = runtime; self.booted = booted
        }
    }

    /// Lists the available devices as JSON.
    public static let listCommand = "xcrun simctl list devices available -j 2>/dev/null"

    public static func parse(_ output: String) -> [Device] {
        guard let start = output.firstIndex(of: "{"), let json = try? JSONValue.parse(Data(output[start...].utf8)),
              let byRuntime = json["devices"]?.objectValue else { return [] }
        var out: [Device] = []
        for (key, list) in byRuntime {
            let runtime = runtimeName(key)
            for d in list.arrayValue ?? [] {
                guard let udid = d["udid"]?.stringValue, let name = d["name"]?.stringValue,
                      d["isAvailable"]?.boolValue != false else { continue }
                out.append(Device(udid: udid, name: name, runtime: runtime, booted: d["state"]?.stringValue == "Booted"))
            }
        }
        // Booted first, then the newest runtime, iPhones before iPads, then by name.
        return out.sorted {
            if $0.booted != $1.booted { return $0.booted }
            if $0.runtime != $1.runtime { return $0.runtime.compare($1.runtime, options: .numeric) == .orderedDescending }
            let p0 = $0.name.hasPrefix("iPhone"), p1 = $1.name.hasPrefix("iPhone")
            if p0 != p1 { return p0 }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-2" → "iOS 27.2"
    static func runtimeName(_ key: String) -> String {
        guard let last = key.split(separator: ".").last else { return key }
        let parts = last.split(separator: "-")
        guard let os = parts.first else { return String(last) }
        return os + " " + parts.dropFirst().joined(separator: ".")
    }

    static func valid(_ udid: String) -> Bool {
        udid.range(of: "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$", options: .regularExpression) != nil
    }

    /// Prints the screenshot as base64 between markers (PNG). The file is the one `mktemp` made (private to the account),
    /// and it is removed afterwards.
    public static func screenshotCommand(_ udid: String) -> String? {
        guard valid(udid) else { return nil }
        return """
        F=$(mktemp -t deckhand-shot) || { echo "@@failed no temporary file"; exit 0; }
        E=$(xcrun simctl io \(udid) screenshot --type=png "$F" 2>&1); ok=$?
        # Devices with two screens (foldables) want a display: take the first one simctl names.
        if [ $ok -ne 0 ]; then D=$(printf '%s' "$E" | grep -o -- '--display=[0-9]*' | head -n 1)
          [ -n "$D" ] && { E=$(xcrun simctl io \(udid) screenshot --type=png "$D" "$F" 2>&1); ok=$?; }; fi
        if [ $ok -eq 0 ]; then echo '@@png'; base64 < "$F" | tr -d '\\n'; echo; echo '@@end'
        else echo "@@failed $E" | tail -n 3; fi
        rm -f "$F"
        """
    }

    public static func parseScreenshot(_ output: String) -> Data? {
        guard let start = output.range(of: "@@png\n"), let end = output.range(of: "\n@@end", range: start.upperBound..<output.endIndex) else { return nil }
        return Data(base64Encoded: String(output[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Boots a device and opens the Simulator app on the Mac's screen (when someone is logged in there).
    public static func bootCommand(_ udid: String) -> String? {
        guard valid(udid) else { return nil }
        return "xcrun simctl boot \(udid) 2>&1 | grep -v 'Unable to boot device in current state: Booted'; xcrun simctl bootstatus \(udid) -b >/dev/null 2>&1; open -a Simulator >/dev/null 2>&1; echo '@@ok'"
    }

    public static func shutdownCommand(_ udid: String) -> String? {
        guard valid(udid) else { return nil }
        return "xcrun simctl shutdown \(udid) >/dev/null 2>&1; echo '@@ok'"
    }
}
