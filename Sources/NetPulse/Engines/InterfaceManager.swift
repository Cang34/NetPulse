import Foundation
import Darwin
import Combine

@MainActor
final class InterfaceManager: ObservableObject {
    @Published var interfaces: [NetworkInterfaceInfo] = []
    @Published var activeTUNInterfaces: [NetworkInterfaceInfo] = []
    @Published var hasTUNRouteHijack: Bool = false
    @Published var tunHijackSummary: String = ""

    /// Simple global toggle: true = 绕过 VPN TUN (物理网卡直连), false = 不绕过 (跟随系统路由/VPN)
    @Published var bypassTUN: Bool = true
    @Published var selectedPhysicalInterface: String = "" // empty = auto primary physical NIC
    @Published var customBypassDNS: String = "" // empty = auto DHCP + fallback

    @Published var isRefreshing: Bool = false

    init() {
        Task {
            await refresh()
        }
    }

    var physicalInterfaces: [NetworkInterfaceInfo] {
        interfaces.filter { $0.kind == .physical && $0.isUp && $0.ipv4 != nil }
    }

    var selectableInterfaces: [NetworkInterfaceInfo] {
        interfaces.filter { $0.isUp && ($0.ipv4 != nil || $0.ipv6 != nil) && $0.kind != .loopback }
    }

    /// Best physical egress interface for automatic VPN TUN bypass.
    var primaryPhysicalInterface: NetworkInterfaceInfo? {
        if let def = physicalInterfaces.first(where: { $0.isDefaultGateway }) {
            return def
        }
        if let withGw = physicalInterfaces.first(where: { $0.gateway != nil }) {
            return withGw
        }
        return physicalInterfaces.first
    }

    /// Active physical interface used when `bypassTUN` is enabled.
    var activeBypassInterface: NetworkInterfaceInfo? {
        if !selectedPhysicalInterface.isEmpty,
           let chosen = physicalInterfaces.first(where: { $0.name == selectedPhysicalInterface }) {
            return chosen
        }
        return primaryPhysicalInterface
    }

    /// Resolves the effective routing config from the global `bypassTUN` toggle.
    func effectiveConfig() -> EffectiveRoutingConfig {
        if bypassTUN {
            let iface = activeBypassInterface
            let dnsServers = buildBypassDNSList(for: iface)
            if let iface = iface {
                return EffectiveRoutingConfig(
                    boundInterface: iface.name,
                    modeLabel: "绕过 TUN · \(iface.name)",
                    isBypassingTUN: true,
                    bypassDNSServers: dnsServers
                )
            } else {
                return EffectiveRoutingConfig(
                    boundInterface: nil,
                    modeLabel: "未检测到物理网卡",
                    isBypassingTUN: false,
                    bypassDNSServers: dnsServers
                )
            }
        } else {
            return EffectiveRoutingConfig(
                boundInterface: nil,
                modeLabel: "不绕过 TUN",
                isBypassingTUN: false,
                bypassDNSServers: []
            )
        }
    }

    func buildBypassDNSList(for iface: NetworkInterfaceInfo?) -> [String] {
        var list: [String] = []
        let trimmed = customBypassDNS.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            for part in trimmed.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }) {
                let ip = String(part)
                if IPUtils.isIPv4(ip), !list.contains(ip) {
                    list.append(ip)
                }
            }
        }
        if let dhcp = iface?.dhcpDNS {
            for ip in dhcp where IPUtils.isIPv4(ip) && !IPUtils.isFakeIP(ip) && !list.contains(ip) {
                list.append(ip)
            }
        }
        for fallback in ["223.5.5.5", "119.29.29.29", "8.8.8.8"] {
            if !list.contains(fallback) {
                list.append(fallback)
            }
        }
        return list
    }

    func interfaceName(forLocalIP ip: String?) -> String? {
        guard let ip = ip else { return nil }
        return interfaces.first(where: { $0.ipv4 == ip || $0.ipv6 == ip })?.name
    }

    func isLocalIPOnTUN(_ ip: String?) -> Bool {
        guard let ip = ip else { return false }
        if IPUtils.isFakeIP(ip) { return true }
        if let iface = interfaces.first(where: { $0.ipv4 == ip || $0.ipv6 == ip }) {
            return iface.kind == .vpnTun
        }
        return false
    }

    func refresh() async {
        isRefreshing = true
        let snapshot = await Self.discoverAll()
        self.interfaces = snapshot.interfaces
        self.activeTUNInterfaces = snapshot.interfaces.filter { $0.kind == .vpnTun && $0.isUp && ($0.ipv4 != nil || $0.ipv6 != nil) }
        self.hasTUNRouteHijack = snapshot.hasTUNRouteHijack
        self.tunHijackSummary = snapshot.tunHijackSummary

        if selectedPhysicalInterface.isEmpty || !physicalInterfaces.contains(where: { $0.name == selectedPhysicalInterface }) {
            selectedPhysicalInterface = primaryPhysicalInterface?.name ?? ""
        }
        isRefreshing = false
    }

    // MARK: - Low-level macOS Discovery

    private struct DiscoverySnapshot: Sendable {
        let interfaces: [NetworkInterfaceInfo]
        let hasTUNRouteHijack: Bool
        let tunHijackSummary: String
    }

    nonisolated private static func discoverAll() async -> DiscoverySnapshot {
        async let hwPortsTask = ShellRunner.run(executable: "/usr/sbin/networksetup", arguments: ["-listallhardwareports"], timeout: 5)
        async let routesTask = ShellRunner.run(executable: "/usr/sbin/netstat", arguments: ["-rn", "-f", "inet"], timeout: 5)

        let rawAddrs = readIfAddrs()
        let hwPorts = parseHardwarePorts(await hwPortsTask.stdout)
        let routeInfo = parseRoutes(await routesTask.stdout)

        // Query DHCP info for active physical interfaces in parallel
        var dhcpCache: [String: (gateway: String?, dns: [String])] = [:]
        let physicalNames = rawAddrs.keys.filter { name in
            name.hasPrefix("en") && rawAddrs[name]?.ipv4 != nil
        }
        await withTaskGroup(of: (String, String?, [String]).self) { group in
            for name in physicalNames {
                group.addTask {
                    let res = await ShellRunner.run(executable: "/usr/sbin/ipconfig", arguments: ["getpacket", name], timeout: 3)
                    let parsed = parseDHCPPacket(res.stdout)
                    return (name, parsed.gateway, parsed.dns)
                }
            }
            for await (name, gw, dns) in group {
                dhcpCache[name] = (gw, dns)
            }
        }

        var list: [NetworkInterfaceInfo] = []
        for (name, raw) in rawAddrs {
            let kind = classifyInterface(name: name, hwName: hwPorts[name])
            let displayName = hwPorts[name] ?? friendlyName(for: name, kind: kind)
            let isDefault = routeInfo.defaultInterfaces.contains(name)
            let gw = dhcpCache[name]?.gateway ?? routeInfo.interfaceGateway[name]
            let dns = dhcpCache[name]?.dns ?? []

            // Filter out completely idle virtual/awdl/llw noise without IP
            if raw.ipv4 == nil && raw.ipv6 == nil && kind != .physical {
                continue
            }

            let info = NetworkInterfaceInfo(
                name: name,
                displayName: displayName,
                kind: kind,
                ipv4: raw.ipv4,
                netmask: raw.netmask,
                ipv6: raw.ipv6,
                macAddress: raw.mac,
                isUp: raw.isUp,
                isRunning: raw.isRunning,
                isDefaultGateway: isDefault,
                gateway: gw,
                dhcpDNS: dns
            )
            list.append(info)
        }

        list.sort { a, b in
            func rank(_ i: NetworkInterfaceInfo) -> Int {
                if i.kind == .physical && i.isDefaultGateway && i.ipv4 != nil { return 0 }
                if i.kind == .physical && i.ipv4 != nil { return 1 }
                if i.kind == .vpnTun && i.ipv4 != nil { return 2 }
                if i.kind == .physical { return 3 }
                if i.kind == .virtualBridge { return 4 }
                if i.kind == .loopback { return 6 }
                return 5
            }
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }

        return DiscoverySnapshot(
            interfaces: list,
            hasTUNRouteHijack: routeInfo.tunRouteCount > 0,
            tunHijackSummary: routeInfo.tunSummary
        )
    }

    private struct RawIfAddr {
        var ipv4: String?
        var netmask: String?
        var ipv6: String?
        var mac: String?
        var isUp: Bool = false
        var isRunning: Bool = false
    }

    nonisolated private static func readIfAddrs() -> [String: RawIfAddr] {
        var result: [String: RawIfAddr] = [:]
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return result
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0

            var entry = result[name] ?? RawIfAddr()
            entry.isUp = entry.isUp || isUp
            entry.isRunning = entry.isRunning || isRunning

            if let addr = current.pointee.ifa_addr {
                let family = Int32(addr.pointee.sa_family)
                if family == AF_INET {
                    var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostBuf)
                        if entry.ipv4 == nil || (!ip.hasPrefix("169.254.") && (entry.ipv4?.hasPrefix("169.254.") ?? false)) {
                            entry.ipv4 = ip
                        }
                    }
                    if let maskAddr = current.pointee.ifa_netmask {
                        var maskBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(maskAddr, socklen_t(maskAddr.pointee.sa_len), &maskBuf, socklen_t(maskBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                            entry.netmask = String(cString: maskBuf)
                        }
                    }
                } else if family == AF_INET6 {
                    var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip6 = String(cString: hostBuf).split(separator: "%").first.map(String.init) ?? ""
                        if !ip6.hasPrefix("fe80:") && entry.ipv6 == nil {
                            entry.ipv6 = ip6
                        }
                    }
                } else if family == AF_LINK {
                    addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { sdl in
                        let alen = Int(sdl.pointee.sdl_alen)
                        let nlen = Int(sdl.pointee.sdl_nlen)
                        if alen == 6 {
                            let basePtr = UnsafeRawPointer(sdl).advanced(by: MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + nlen)
                            let bytes = UnsafeBufferPointer(start: basePtr.assumingMemoryBound(to: UInt8.self), count: 6)
                            let macStr = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
                            if macStr != "00:00:00:00:00:00" {
                                entry.mac = macStr
                            }
                        }
                    }
                }
            }

            result[name] = entry
            ptr = current.pointee.ifa_next
        }
        return result
    }

    nonisolated private static func parseHardwarePorts(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        var currentPort: String?
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Hardware Port:") {
                currentPort = trimmed.replacingOccurrences(of: "Hardware Port:", with: "").trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("Device:"), let portName = currentPort {
                let dev = trimmed.replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
                map[dev] = portName
                currentPort = nil
            }
        }
        return map
    }

    private struct RouteSummary {
        var defaultInterfaces: Set<String> = []
        var interfaceGateway: [String: String] = [:]
        var tunRouteCount: Int = 0
        var tunSummary: String = ""
    }

    nonisolated private static func parseRoutes(_ text: String) -> RouteSummary {
        var summary = RouteSummary()
        var tunIfaces: [String: Int] = [:]

        for line in text.split(separator: "\n") {
            let cols = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard cols.count >= 4 else { continue }
            let dest = cols[0]
            let gw = cols[1]
            let netif = cols[3]

            if dest == "default" && IPUtils.isIPv4(gw) {
                summary.defaultInterfaces.insert(netif)
                if summary.interfaceGateway[netif] == nil {
                    summary.interfaceGateway[netif] = gw
                }
            }
            if netif.hasPrefix("utun") || netif.hasPrefix("ppp") || netif.hasPrefix("ipsec") || netif.hasPrefix("tun") {
                tunIfaces[netif, default: 0] += 1
            }
        }

        summary.tunRouteCount = tunIfaces.values.reduce(0, +)
        if !tunIfaces.isEmpty {
            let parts = tunIfaces.sorted(by: { $0.value > $1.value }).map { "\($0.key) (\($0.value) 条路由)" }
            summary.tunSummary = parts.joined(separator: ", ")
        }
        return summary
    }

    nonisolated private static func parseDHCPPacket(_ text: String) -> (gateway: String?, dns: [String]) {
        var gw: String?
        var dns: [String] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("router"), let braceStart = trimmed.firstIndex(of: "{"), let braceEnd = trimmed.firstIndex(of: "}") {
                let inner = trimmed[trimmed.index(after: braceStart)..<braceEnd]
                let ips = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if let first = ips.first, IPUtils.isIPv4(first) {
                    gw = first
                }
            } else if trimmed.hasPrefix("domain_name_server"), let braceStart = trimmed.firstIndex(of: "{"), let braceEnd = trimmed.firstIndex(of: "}") {
                let inner = trimmed[trimmed.index(after: braceStart)..<braceEnd]
                let ips = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { IPUtils.isIPv4($0) }
                dns.append(contentsOf: ips)
            }
        }
        return (gw, dns)
    }

    nonisolated private static func classifyInterface(name: String, hwName: String?) -> InterfaceKind {
        if name.hasPrefix("lo") { return .loopback }
        if name.hasPrefix("utun") || name.hasPrefix("tun") || name.hasPrefix("tap") || name.hasPrefix("ppp") || name.hasPrefix("ipsec") {
            return .vpnTun
        }
        if name.hasPrefix("bridge") || name.hasPrefix("vmenet") || name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("ap") || name.hasPrefix("anpi") || name.hasPrefix("gif") || name.hasPrefix("stf") {
            return .virtualBridge
        }
        if name.hasPrefix("en") {
            if let hw = hwName, hw.lowercased().contains("thunderbolt bridge") {
                return .virtualBridge
            }
            return .physical
        }
        return .other
    }

    nonisolated private static func friendlyName(for name: String, kind: InterfaceKind) -> String {
        switch kind {
        case .vpnTun: return "VPN / TUN 虚拟隧道"
        case .virtualBridge: return name.hasPrefix("bridge") ? "虚拟网桥 (VM/共享)" : "虚拟接口"
        case .loopback: return "本机回环"
        case .physical: return "物理网卡"
        case .other: return "系统接口"
        }
    }
}
