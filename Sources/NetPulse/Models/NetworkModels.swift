import Foundation
import SwiftUI

// MARK: - Navigation

enum SidebarSection: String, CaseIterable, Identifiable {
    case monitor = "持续监控"
    case portScan = "端口扫描"
    case traceroute = "路由追踪"
    case dnsCompare = "DNS 对比"
    case httpTLS = "HTTP & TLS"
    case localNet = "本机网络"
    case subnetCalc = "子网计算"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .monitor: return "waveform.path.ecg"
        case .portScan: return "square.grid.3x3.topleft.filled"
        case .traceroute: return "point.topleft.down.to.point.bottomright.curvepath"
        case .dnsCompare: return "network.badge.shield.half.filled"
        case .httpTLS: return "lock.shield"
        case .localNet: return "macmini"
        case .subnetCalc: return "function"
        }
    }

    var subtitle: String {
        switch self {
        case .monitor: return "TCPing / ICMP Ping"
        case .portScan: return "单机多端口 & 网段探测"
        case .traceroute: return "单次追踪 & 持续 MTR"
        case .dnsCompare: return "多源解析 & Fake-IP 识别"
        case .httpTLS: return "分段耗时 & 证书检验"
        case .localNet: return "网卡 / 路由 / 端口 / 公网出口"
        case .subnetCalc: return "CIDR 划分子网 & 端口速查"
        }
    }
}

// MARK: - Routing / VPN TUN Bypass

struct EffectiveRoutingConfig: Sendable, Equatable {
    /// Non-nil interface name (e.g. "en0") when binding via IP_BOUND_IF / -b / -i / --interface.
    let boundInterface: String?
    /// Human-readable label for display.
    let modeLabel: String
    /// Whether this config intends to bypass VPN TUN.
    let isBypassingTUN: Bool
    /// DNS servers to query directly over `boundInterface` when resolving domain names in bypass mode.
    let bypassDNSServers: [String]
}

// MARK: - Network Interfaces

enum InterfaceKind: String, Codable, Sendable {
    case physical = "物理网卡"
    case vpnTun = "VPN / TUN"
    case virtualBridge = "虚拟/桥接"
    case loopback = "回环"
    case other = "其他"
}

struct NetworkInterfaceInfo: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let displayName: String
    let kind: InterfaceKind
    let ipv4: String?
    let netmask: String?
    let ipv6: String?
    let macAddress: String?
    let isUp: Bool
    let isRunning: Bool
    let isDefaultGateway: Bool
    let gateway: String?
    let dhcpDNS: [String]

    var label: String {
        if let ip = ipv4 {
            return "\(name) (\(displayName)) · \(ip)"
        }
        return "\(name) (\(displayName))"
    }

    var shortLabel: String {
        if let ip = ipv4 {
            return "\(name) · \(ip)"
        }
        return name
    }
}

// MARK: - Continuous Monitor Models

enum ProbeProtocol: String, CaseIterable, Identifiable, Codable, Sendable {
    case tcp = "TCP"
    case icmp = "ICMP"

    var id: String { rawValue }
}

enum ProbeStatus: String, Codable, Sendable {
    case open = "通"
    case refused = "被拒(RST)"
    case timeout = "超时"
    case unreachable = "不可达"
    case dnsError = "DNS失败"
    case error = "错误"

    var isReachable: Bool {
        self == .open
    }

    var color: Color {
        switch self {
        case .open: return .green
        case .refused: return .orange
        case .timeout: return .red
        case .unreachable: return .red
        case .dnsError: return .purple
        case .error: return .red
        }
    }
}

struct ProbeSample: Identifiable, Sendable {
    let id = UUID()
    let seq: Int
    let timestamp: Date
    let status: ProbeStatus
    let rttMs: Double?
    let resolvedIP: String?
    let localIP: String?
    let localInterface: String?
    let usedTUN: Bool
    let isFakeIP: Bool
    let detail: String

    var formattedTime: String {
        Self.timeFormatter.string(from: timestamp)
    }

    var formattedFullTime: String {
        Self.fullTimeFormatter.string(from: timestamp)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let fullTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}

// MARK: - Port Scan Models

struct PortScanResult: Identifiable, Sendable {
    let id = UUID()
    let host: String
    let resolvedIP: String?
    let port: Int
    let serviceName: String
    let status: ProbeStatus
    let rttMs: Double?
    let localIP: String?
    let usedTUN: Bool
    let detail: String
}

// MARK: - Traceroute / MTR Models

struct TracerouteHop: Identifiable, Sendable {
    var id: Int { ttl }
    let ttl: Int
    var ip: String
    var sent: Int
    var received: Int
    var lastMs: Double?
    var minMs: Double?
    var maxMs: Double?
    var sumMs: Double
    var tag: String

    var lossPercent: Double {
        guard sent > 0 else { return 0 }
        return Double(sent - received) / Double(sent) * 100.0
    }

    var avgMs: Double? {
        guard received > 0 else { return nil }
        return sumMs / Double(received)
    }
}

// MARK: - DNS Models

enum DNSRecordType: String, CaseIterable, Identifiable, Sendable {
    case A = "A"
    case AAAA = "AAAA"
    case CNAME = "CNAME"
    case MX = "MX"
    case TXT = "TXT"
    case NS = "NS"

    var id: String { rawValue }

    var qtypeCode: UInt16 {
        switch self {
        case .A: return 1
        case .NS: return 2
        case .CNAME: return 5
        case .MX: return 15
        case .TXT: return 16
        case .AAAA: return 28
        }
    }
}

struct DNSServerSpec: Identifiable, Hashable, Sendable {
    var id: String { "\(name)-\(address)" }
    let name: String
    let address: String // "system" means OS resolver
    let isSystemDefault: Bool
}

struct DNSAnswerRecord: Hashable, Sendable {
    let type: String
    let value: String
    let ttl: UInt32
    let isFakeIP: Bool
}

struct DNSQueryResult: Identifiable, Sendable {
    let id = UUID()
    let serverName: String
    let serverAddress: String
    let queryMode: String
    let records: [DNSAnswerRecord]
    let rttMs: Double?
    let error: String?
    let containsFakeIP: Bool
}

// MARK: - HTTP & TLS Models

struct TLSCertificateInfo: Sendable {
    let protocolVersion: String
    let cipherSuite: String
    let subject: String
    let commonName: String
    let issuer: String
    let startDateRaw: String
    let expireDateRaw: String
    let expireDate: Date?
    let daysRemaining: Int?
    let sanMatch: String
    let verifyStatus: String
}

struct HTTPTLSResult: Sendable {
    let url: String
    let finalURL: String
    let statusCode: Int
    let httpVersion: String
    let resolvedIP: String
    let localIP: String
    let boundInterface: String?
    let usedTUN: Bool
    let isFakeIP: Bool
    let dnsMs: Double
    let tcpMs: Double
    let tlsMs: Double
    let ttfbMs: Double
    let transferMs: Double
    let totalMs: Double
    let downloadBytes: Int
    let headers: [(String, String)]
    let redirectChain: [String]
    let tlsInfo: TLSCertificateInfo?
    let error: String?
}

// MARK: - Local Network Info Models

struct RouteEntry: Identifiable, Sendable {
    let id = UUID()
    let destination: String
    let gateway: String
    let flags: String
    let netif: String
    let isDefault: Bool
    let isTUN: Bool
}

struct ListeningPortEntry: Identifiable, Sendable {
    let id = UUID()
    let proto: String
    let processName: String
    let pid: String
    let user: String
    let address: String
    let port: String
}

struct ARPEntry: Identifiable, Sendable {
    let id = UUID()
    let ip: String
    let mac: String
    let interfaceName: String
    let raw: String
}

struct EgressIPInfo: Sendable {
    let publicIPText: String?
    let localIP: String?
    let boundInterface: String?
    let bypassedTUN: Bool
    let latencyMs: Double?
    let error: String?
}

// MARK: - IP Utilities

enum IPUtils {
    /// Checks if IPv4 address is in RFC 2544 198.18.0.0/15 (commonly used as Clash/Surge/sing-box TUN Fake-IP).
    static func isFakeIP(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 198 && (parts[1] == 18 || parts[1] == 19)
    }

    static func isIPv4(_ str: String) -> Bool {
        var addr = in_addr()
        return str.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }

    static func isIPv6(_ str: String) -> Bool {
        var addr = in6_addr()
        return str.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    static func isIPAddress(_ str: String) -> Bool {
        isIPv4(str) || isIPv6(str)
    }

    static func classifyIP(_ ip: String) -> String {
        if isFakeIP(ip) { return "Fake-IP (TUN)" }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return ip.contains(":") ? "IPv6" : "" }
        if parts[0] == 10 { return "内网 (RFC1918)" }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return "内网 (RFC1918)" }
        if parts[0] == 192 && parts[1] == 168 { return "内网 (RFC1918)" }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return "CGNAT / 内网" }
        if parts[0] == 127 { return "本机回环" }
        if parts[0] == 169 && parts[1] == 254 { return "链路本地" }
        return "公网"
    }

    /// Parses user input like "10.0.0.1:443", "baidu.com 443", "https://example.com:8443/path", "[::1]:443"
    static func parseHostAndPort(_ raw: String, fallbackPort: Int = 443) -> (host: String, port: Int) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var detectedPort: Int? = nil

        if s.lowercased().hasPrefix("https://") {
            s = String(s.dropFirst(8))
            detectedPort = 443
        } else if s.lowercased().hasPrefix("http://") {
            s = String(s.dropFirst(7))
            detectedPort = 80
        }

        // Strip path/query
        if let slashIdx = s.firstIndex(of: "/") {
            s = String(s[..<slashIdx])
        }

        // Space separated: "host port"
        let spaceParts = s.split(whereSeparator: { $0.isWhitespace })
        if spaceParts.count >= 2, let p = Int(spaceParts[1]), (1...65535).contains(p) {
            return (String(spaceParts[0]), p)
        }

        // Bracketed IPv6: [2400::1]:443
        if s.hasPrefix("["), let closeBracket = s.firstIndex(of: "]") {
            let host = String(s[s.index(after: s.startIndex)..<closeBracket])
            let after = s[s.index(after: closeBracket)...]
            if after.hasPrefix(":"), let p = Int(after.dropFirst()), (1...65535).contains(p) {
                return (host, p)
            }
            return (host, detectedPort ?? fallbackPort)
        }

        // Host:Port (only if single colon, so raw IPv6 isn't split)
        let colonCount = s.filter { $0 == ":" }.count
        if colonCount == 1, let colonIdx = s.lastIndex(of: ":") {
            let hostPart = String(s[..<colonIdx])
            let portPart = String(s[s.index(after: colonIdx)...])
            if let p = Int(portPart), (1...65535).contains(p) {
                return (hostPart, p)
            }
        }

        return (s, detectedPort ?? fallbackPort)
    }

    static func commonServiceName(for port: Int) -> String {
        switch port {
        case 21: return "FTP"
        case 22: return "SSH"
        case 23: return "Telnet"
        case 25: return "SMTP"
        case 53: return "DNS"
        case 80: return "HTTP"
        case 110: return "POP3"
        case 123: return "NTP"
        case 135: return "RPC"
        case 139: return "NetBIOS"
        case 143: return "IMAP"
        case 161: return "SNMP"
        case 389: return "LDAP"
        case 443: return "HTTPS"
        case 445: return "SMB"
        case 465: return "SMTPS"
        case 514: return "Syslog"
        case 587: return "Submission"
        case 636: return "LDAPS"
        case 993: return "IMAPS"
        case 995: return "POP3S"
        case 1080: return "SOCKS"
        case 1433: return "MSSQL"
        case 1521: return "Oracle"
        case 1723: return "PPTP"
        case 1812: return "RADIUS"
        case 2049: return "NFS"
        case 3306: return "MySQL"
        case 3389: return "RDP"
        case 4433: return "HTTPS-Alt"
        case 5432: return "PostgreSQL"
        case 5900: return "VNC"
        case 6379: return "Redis"
        case 6443: return "K8s-API"
        case 7890: return "Proxy"
        case 8000: return "HTTP-Alt"
        case 8080: return "HTTP-Proxy"
        case 8443: return "HTTPS-Alt"
        case 8888: return "HTTP-Alt"
        case 9000: return "App"
        case 9090: return "Console"
        case 9200: return "Elasticsearch"
        case 27017: return "MongoDB"
        default: return "TCP/\(port)"
        }
    }
}
