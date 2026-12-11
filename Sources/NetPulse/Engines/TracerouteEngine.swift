import Foundation

enum TracerouteEngine {
    struct HopEvent: Sendable {
        let ttl: Int
        let ip: String? // nil means "*"
        let rttMs: Double?
    }

    /// Runs a single pass of `/usr/sbin/traceroute` streaming each hop as it arrives.
    static func runSinglePass(
        targetIP: String,
        maxHops: Int,
        waitSeconds: Int,
        boundInterface: String?,
        onHop: @escaping @Sendable (HopEvent) -> Void
    ) async {
        let isV6 = IPUtils.isIPv6(targetIP)
        let executable = isV6 ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute"
        var args: [String] = ["-n", "-q", "1", "-w", "\(max(1, waitSeconds))", "-m", "\(max(1, min(maxHops, 64)))"]
        if let iface = boundInterface, !iface.isEmpty {
            args.append(contentsOf: ["-i", iface])
        }
        args.append(targetIP)

        let stream = ShellRunner.streamLines(executable: executable, arguments: args)
        for await line in stream {
            if Task.isCancelled { break }
            if let hop = parseTracerouteLine(line) {
                onHop(hop)
            }
        }
    }

    /// Parses lines like:
    /// ` 1  192.200.203.1  2.345 ms`
    /// ` 2  *`
    /// ` 3  117.10.132.1  4.723 ms`
    static func parseTracerouteLine(_ line: String) -> HopEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("traceroute") else { return nil }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard parts.count >= 2, let ttl = Int(parts[0]) else { return nil }

        if parts[1] == "*" {
            return HopEvent(ttl: ttl, ip: nil, rttMs: nil)
        }

        let ip = parts[1]
        var rtt: Double? = nil
        if parts.count >= 3, let val = Double(parts[2]) {
            rtt = val
        }
        return HopEvent(ttl: ttl, ip: ip, rttMs: rtt)
    }
}
