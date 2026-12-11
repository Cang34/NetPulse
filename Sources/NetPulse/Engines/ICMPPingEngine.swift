import Foundation

struct ICMPProbeOutcome: Sendable {
    let status: ProbeStatus
    let rttMs: Double?
    let ttl: Int?
    let resolvedIP: String?
    let isFakeIP: Bool
    let detail: String
}

enum ICMPPingEngine {
    static func probeOnce(
        host: String,
        timeout: TimeInterval,
        routing: EffectiveRoutingConfig,
        preResolvedIP: String? = nil
    ) async -> ICMPProbeOutcome {
        let targetIP: String
        let isFakeIP: Bool

        if let pre = preResolvedIP, IPUtils.isIPAddress(pre) {
            targetIP = pre
            isFakeIP = IPUtils.isFakeIP(pre)
        } else {
            let dns = await BoundDNSResolver.resolveHost(host, routing: routing, timeout: min(timeout, 2.5))
            guard let ip = dns.ip else {
                return ICMPProbeOutcome(
                    status: .dnsError,
                    rttMs: nil,
                    ttl: nil,
                    resolvedIP: nil,
                    isFakeIP: false,
                    detail: dns.error ?? "DNS 解析失败"
                )
            }
            targetIP = ip
            isFakeIP = dns.isFakeIP
        }

        let isV6 = IPUtils.isIPv6(targetIP)
        let executable = isV6 ? "/sbin/ping6" : "/sbin/ping"
        let waitMs = Int(max(500, timeout * 1000))

        var args: [String] = []
        if let iface = routing.boundInterface, !iface.isEmpty {
            if isV6 {
                args.append(contentsOf: ["-b", iface])
            } else {
                args.append(contentsOf: ["-b", iface])
            }
        }
        args.append(contentsOf: ["-c", "1"])
        if !isV6 {
            args.append(contentsOf: ["-W", "\(waitMs)"])
        }
        args.append(targetIP)

        let res = await ShellRunner.run(executable: executable, arguments: args, timeout: timeout + 2.0)
        let combined = res.stdout + "\n" + res.stderr

        // Parse "time=13.104 ms" and "ttl=114"
        if let rtt = extractDouble(from: combined, pattern: #"time=([0-9.]+)\s*ms"#) {
            let ttl = extractInt(from: combined, pattern: #"ttl=([0-9]+)"#)
            let ttlStr = ttl.map { "TTL=\($0)" } ?? ""
            return ICMPProbeOutcome(
                status: .open,
                rttMs: rtt,
                ttl: ttl,
                resolvedIP: targetIP,
                isFakeIP: isFakeIP,
                detail: "ICMP Echo 回复 \(ttlStr)".trimmingCharacters(in: .whitespaces)
            )
        }

        if combined.localizedCaseInsensitiveContains("No route to host") ||
           combined.localizedCaseInsensitiveContains("Host is down") ||
           combined.localizedCaseInsensitiveContains("Network is unreachable") {
            return ICMPProbeOutcome(
                status: .unreachable,
                rttMs: nil,
                ttl: nil,
                resolvedIP: targetIP,
                isFakeIP: isFakeIP,
                detail: "路由或主机不可达"
            )
        }

        return ICMPProbeOutcome(
            status: .timeout,
            rttMs: nil,
            ttl: nil,
            resolvedIP: targetIP,
            isFakeIP: isFakeIP,
            detail: "ICMP 请求超时 (>\(String(format: "%.1f", timeout))s)"
        )
    }

    private static func extractDouble(from text: String, pattern: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return Double(text[r])
    }

    private static func extractInt(from text: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[r])
    }
}
