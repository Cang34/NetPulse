import Foundation

enum PortScannerEngine {
    static let presetCommonPorts = "21,22,23,25,53,80,110,135,139,143,389,443,445,636,1433,1521,3306,3389,4433,5432,5900,6379,6443,8000,8080,8443,8888,9000,9090,9200"
    static let presetWebPorts = "80,443,4433,8000,8008,8080,8081,8443,8888,9000,9090"
    static let presetOpsPorts = "22,23,53,80,161,389,443,445,636,1812,3389,4433,5900,8443"
    static let presetDBPorts = "1433,1521,3306,5432,6379,9200,27017"

    /// Parses port specs like "22,80,443,8080-8090" into sorted unique port numbers.
    static func parsePorts(_ spec: String) -> [Int] {
        var set = Set<Int>()
        let tokens = spec.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" || $0 == "\n" })
        for token in tokens {
            let s = token.trimmingCharacters(in: .whitespaces)
            if s.contains("-") {
                let parts = s.split(separator: "-")
                if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) {
                    let lo = max(1, min(a, b))
                    let hi = min(65535, max(a, b))
                    // Safety cap single range to 4096 ports to keep UI responsive
                    let cappedHi = min(hi, lo + 4095)
                    for p in lo...cappedHi { set.insert(p) }
                }
            } else if let p = Int(s), (1...65535).contains(p) {
                set.insert(p)
            }
        }
        return set.sorted()
    }

    /// Expands either a single host/IP or an IPv4 CIDR (e.g. 192.168.1.0/24) into target hosts.
    static func expandTargets(_ input: String) -> (targets: [String], error: String?) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], "请输入目标主机、IP 或 CIDR 网段") }

        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/")
            guard parts.count == 2,
                  let prefix = Int(parts[1]),
                  (22...32).contains(prefix),
                  let baseUInt = ipv4ToUInt32(String(parts[0])) else {
                return ([], "CIDR 格式无效或范围过大（支持 /22 至 /32）")
            }

            if prefix == 32 {
                return ([uint32ToIPv4(baseUInt)], nil)
            }
            let hostBits = 32 - prefix
            let mask: UInt32 = prefix == 0 ? 0 : (~UInt32(0) << hostBits)
            let network = baseUInt & mask
            let broadcast = network | ~mask

            if prefix == 31 {
                return ([uint32ToIPv4(network), uint32ToIPv4(broadcast)], nil)
            }

            var hosts: [String] = []
            hosts.reserveCapacity(Int(broadcast - network))
            var cur = network &+ 1
            while cur < broadcast {
                hosts.append(uint32ToIPv4(cur))
                cur &+= 1
            }
            return (hosts, nil)
        }

        // Comma/space separated hosts
        let items = trimmed.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return (items, nil)
    }

    static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }

    static func uint32ToIPv4(_ val: UInt32) -> String {
        "\((val >> 24) & 0xFF).\((val >> 16) & 0xFF).\((val >> 8) & 0xFF).\(val & 0xFF)"
    }

    /// Scans all (host, port) pairs with bounded concurrency and streams each completed result.
    static func scan(
        hosts: [String],
        ports: [Int],
        timeout: TimeInterval,
        concurrency: Int,
        routing: EffectiveRoutingConfig,
        tunIPCheck: @escaping @Sendable (String?) -> Bool,
        onResult: @escaping @Sendable (PortScanResult) -> Void
    ) async {
        // Pre-resolve unique hostnames once so we don't repeat DNS for 100 ports on the same host
        var resolvedCache: [String: (ip: String?, error: String?)] = [:]
        for host in Set(hosts) {
            if Task.isCancelled { return }
            if IPUtils.isIPAddress(host) {
                resolvedCache[host] = (host, nil)
            } else {
                let res = await BoundDNSResolver.resolveHost(host, routing: routing, timeout: min(timeout, 2.5))
                resolvedCache[host] = (res.ip, res.error)
            }
        }

        var jobs: [(String, Int)] = []
        jobs.reserveCapacity(hosts.count * ports.count)
        for h in hosts {
            for p in ports {
                jobs.append((h, p))
            }
        }

        let maxWorkers = max(1, min(concurrency, 128))
        let cacheCopy = resolvedCache

        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < jobs.count, !Task.isCancelled else { return }
                let (host, port) = jobs[nextIndex]
                nextIndex += 1

                group.addTask {
                    if Task.isCancelled { return }
                    let resolved = cacheCopy[host]
                    if let err = resolved?.error, resolved?.ip == nil {
                        onResult(PortScanResult(
                            host: host,
                            resolvedIP: nil,
                            port: port,
                            serviceName: IPUtils.commonServiceName(for: port),
                            status: .dnsError,
                            rttMs: nil,
                            localIP: nil,
                            usedTUN: false,
                            detail: err
                        ))
                        return
                    }

                    let outcome = await TCPProbeEngine.probe(
                        host: host,
                        port: port,
                        timeout: timeout,
                        routing: routing,
                        preResolvedIP: resolved?.ip
                    )
                    let usedTun = outcome.isFakeIP || tunIPCheck(outcome.localIP)
                    onResult(PortScanResult(
                        host: host,
                        resolvedIP: outcome.resolvedIP,
                        port: port,
                        serviceName: IPUtils.commonServiceName(for: port),
                        status: outcome.status,
                        rttMs: outcome.rttMs,
                        localIP: outcome.localIP,
                        usedTUN: usedTun,
                        detail: outcome.detail
                    ))
                }
            }

            for _ in 0..<min(maxWorkers, jobs.count) {
                enqueueNext()
            }

            while await group.next() != nil {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                enqueueNext()
            }
        }
    }
}
