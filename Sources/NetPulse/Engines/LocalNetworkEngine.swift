import Foundation

enum LocalNetworkEngine {
    static func fetchRoutes() async -> [RouteEntry] {
        let res = await ShellRunner.run(executable: "/usr/sbin/netstat", arguments: ["-rn", "-f", "inet"], timeout: 5)
        var entries: [RouteEntry] = []
        var inTable = false

        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Destination") {
                inTable = true
                continue
            }
            guard inTable, !trimmed.isEmpty else { continue }
            let cols = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard cols.count >= 4 else { continue }
            let dest = cols[0]
            let gw = cols[1]
            let flags = cols[2]
            let netif = cols[3]
            let isTun = netif.hasPrefix("utun") || netif.hasPrefix("ppp") || netif.hasPrefix("ipsec") || netif.hasPrefix("tun")
            entries.append(RouteEntry(
                destination: dest,
                gateway: gw,
                flags: flags,
                netif: netif,
                isDefault: dest == "default",
                isTUN: isTun
            ))
        }
        return entries
    }

    static func fetchListeningPorts() async -> [ListeningPortEntry] {
        async let tcpTask = ShellRunner.run(executable: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"], timeout: 6)
        async let udpTask = ShellRunner.run(executable: "/usr/sbin/lsof", arguments: ["-nP", "-iUDP"], timeout: 6)

        let tcpOut = await tcpTask.stdout
        let udpOut = await udpTask.stdout

        var results: [ListeningPortEntry] = []
        var seen = Set<String>()

        func parseLsof(_ text: String, proto: String) {
            for (idx, line) in text.split(separator: "\n").enumerated() {
                if idx == 0 { continue } // header
                let cols = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard cols.count >= 9 else { continue }
                let proc = cols[0]
                let pid = cols[1]
                let user = cols[2]
                let nameCol = cols[8]
                // Skip established UDP peers with "->"
                if proto == "UDP" && nameCol.contains("->") { continue }

                var addr = nameCol
                var port = ""
                if let colon = nameCol.lastIndex(of: ":") {
                    addr = String(nameCol[..<colon])
                    port = String(nameCol[nameCol.index(after: colon)...])
                }
                let key = "\(proto)|\(pid)|\(addr)|\(port)"
                if !seen.contains(key) {
                    seen.insert(key)
                    results.append(ListeningPortEntry(
                        proto: proto,
                        processName: proc,
                        pid: pid,
                        user: user,
                        address: addr,
                        port: port
                    ))
                }
            }
        }

        parseLsof(tcpOut, proto: "TCP")
        parseLsof(udpOut, proto: "UDP")

        return results.sorted { a, b in
            let pa = Int(a.port) ?? 999999
            let pb = Int(b.port) ?? 999999
            if pa != pb { return pa < pb }
            return a.processName < b.processName
        }
    }

    static func fetchDNSAndProxyRaw() async -> (dns: String, proxy: String) {
        async let dnsTask = ShellRunner.run(executable: "/usr/sbin/scutil", arguments: ["--dns"], timeout: 5)
        async let proxyTask = ShellRunner.run(executable: "/usr/sbin/scutil", arguments: ["--proxy"], timeout: 5)
        return (await dnsTask.stdout, await proxyTask.stdout)
    }

    static func fetchARP() async -> [ARPEntry] {
        let res = await ShellRunner.run(executable: "/usr/sbin/arp", arguments: ["-an"], timeout: 5)
        var list: [ARPEntry] = []
        for line in res.stdout.split(separator: "\n") {
            let s = String(line)
            // Example: ? (192.200.203.1) at aa:bb:cc:dd:ee:ff on en0 ifscope [ethernet]
            var ip = ""
            if let l = s.firstIndex(of: "("), let r = s.firstIndex(of: ")"), l < r {
                ip = String(s[s.index(after: l)..<r])
            }
            var mac = ""
            if let atRange = s.range(of: " at ") {
                let after = s[atRange.upperBound...]
                mac = after.split(separator: " ").first.map(String.init) ?? ""
            }
            var iface = ""
            if let onRange = s.range(of: " on ") {
                let after = s[onRange.upperBound...]
                iface = after.split(separator: " ").first.map(String.init) ?? ""
            }
            if !ip.isEmpty {
                list.append(ARPEntry(ip: ip, mac: mac, interfaceName: iface, raw: s))
            }
        }
        return list
    }

    /// Queries public egress IP following the current routing config (bypass TUN or not).
    static func fetchCurrentEgressIP(routing: EffectiveRoutingConfig) async -> EgressIPInfo {
        let res = await fetchPublicIP(
            boundInterface: routing.boundInterface,
            bypassDNS: routing.bypassDNSServers
        )
        return EgressIPInfo(
            publicIPText: res.result,
            localIP: res.localIP,
            boundInterface: routing.boundInterface,
            bypassedTUN: routing.isBypassingTUN,
            latencyMs: res.latencyMs,
            error: res.error
        )
    }

    private struct IPFetchResult: Sendable {
        let result: String?
        let localIP: String?
        let latencyMs: Double?
        let error: String?
    }

    private static func fetchPublicIP(boundInterface: String?, bypassDNS: [String]) async -> IPFetchResult {
        // Endpoints ordered for fast domestic + international fallback
        let endpoints: [(host: String, path: String, useHTTPS: Bool)] = [
            ("myip.ipip.net", "/", false),
            ("4.ipw.cn", "/", false),
            ("ifconfig.me", "/ip", false)
        ]

        var lastError = "查询失败"
        for ep in endpoints {
            let port = ep.useHTTPS ? 443 : 80
            let scheme = ep.useHTTPS ? "https" : "http"
            let url = "\(scheme)://\(ep.host)\(ep.path)"

            var args: [String] = ["-4", "-sS", "--connect-timeout", "3", "--max-time", "5"]

            if let iface = boundInterface, !iface.isEmpty {
                let cfg = EffectiveRoutingConfig(
                    boundInterface: iface,
                    modeLabel: iface,
                    isBypassingTUN: true,
                    bypassDNSServers: bypassDNS
                )
                let dns = await BoundDNSResolver.resolveHost(ep.host, routing: cfg, timeout: 2.0)
                guard let ip = dns.ip else {
                    lastError = dns.error ?? "直连 DNS 失败"
                    continue
                }
                args.append(contentsOf: ["--interface", iface, "--noproxy", "*", "--resolve", "\(ep.host):\(port):\(ip)"])
            }

            args.append(contentsOf: ["-w", "\n__META__%{local_ip}|%{time_total}", url])
            let res = await ShellRunner.run(executable: "/usr/bin/curl", arguments: args, timeout: 6)

            if res.exitCode == 0, let range = res.stdout.range(of: "\n__META__") {
                let body = String(res.stdout[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let meta = String(res.stdout[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = meta.split(separator: "|").map(String.init)
                let localIP = parts.first
                let totalMs = parts.count > 1 ? (Double(parts[1]) ?? 0) * 1000.0 : nil
                if !body.isEmpty {
                    return IPFetchResult(result: body, localIP: localIP, latencyMs: totalMs, error: nil)
                }
            } else {
                lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if lastError.isEmpty { lastError = "无法访问 \(ep.host)" }
            }
        }
        return IPFetchResult(result: nil, localIP: nil, latencyMs: nil, error: lastError)
    }
}
