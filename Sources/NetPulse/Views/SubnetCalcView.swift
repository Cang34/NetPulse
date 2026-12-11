import SwiftUI

@MainActor
final class SubnetCalcVM: ObservableObject {
    @Published var ipInput: String = "192.168.10.50"
    @Published var prefixLength: Int = 24
    @Published var portSearch: String = ""
}

struct SubnetCalcView: View {
    @ObservedObject var vm: SubnetCalcVM

    private struct SubnetDetails {
        let ip: String
        let prefix: Int
        let netmask: String
        let wildcard: String
        let network: String
        let broadcast: String
        let firstUsable: String
        let lastUsable: String
        let totalAddresses: UInt64
        let usableHosts: UInt64
        let ipType: String
        let binaryIP: String
        let binaryMask: String
    }

    private var details: SubnetDetails? {
        var rawIP = vm.ipInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var pref = vm.prefixLength
        if rawIP.contains("/") {
            let parts = rawIP.split(separator: "/")
            if parts.count == 2, let p = Int(parts[1]), (0...32).contains(p) {
                rawIP = String(parts[0])
                pref = p
            }
        }

        guard let ipVal = PortScannerEngine.ipv4ToUInt32(rawIP) else { return nil }
        let mask: UInt32 = pref == 0 ? 0 : (~UInt32(0) << (32 - pref))
        let wildcard: UInt32 = ~mask
        let network: UInt32 = ipVal & mask
        let broadcast: UInt32 = network | wildcard
        let total: UInt64 = pref == 0 ? 4_294_967_296 : (UInt64(1) << (32 - pref))
        let usable: UInt64
        let firstU: String
        let lastU: String

        if pref == 32 {
            usable = 1
            firstU = PortScannerEngine.uint32ToIPv4(network)
            lastU = firstU
        } else if pref == 31 {
            usable = 2
            firstU = PortScannerEngine.uint32ToIPv4(network)
            lastU = PortScannerEngine.uint32ToIPv4(broadcast)
        } else {
            usable = total >= 2 ? total - 2 : 0
            firstU = PortScannerEngine.uint32ToIPv4(network &+ 1)
            lastU = PortScannerEngine.uint32ToIPv4(broadcast &- 1)
        }

        return SubnetDetails(
            ip: rawIP,
            prefix: pref,
            netmask: PortScannerEngine.uint32ToIPv4(mask),
            wildcard: PortScannerEngine.uint32ToIPv4(wildcard),
            network: PortScannerEngine.uint32ToIPv4(network),
            broadcast: PortScannerEngine.uint32ToIPv4(broadcast),
            firstUsable: firstU,
            lastUsable: lastU,
            totalAddresses: total,
            usableHosts: usable,
            ipType: IPUtils.classifyIP(rawIP),
            binaryIP: toBinaryDots(ipVal),
            binaryMask: toBinaryDots(mask)
        )
    }

    private let commonPortsRef: [(port: Int, proto: String, service: String, note: String)] = [
        (21, "TCP", "FTP", "文件传输控制端口"),
        (22, "TCP", "SSH / SFTP", "安全远程登录与文件传输"),
        (23, "TCP", "Telnet", "明文远程终端（建议关闭）"),
        (25, "TCP", "SMTP", "邮件发送"),
        (53, "UDP/TCP", "DNS", "域名解析"),
        (80, "TCP", "HTTP", "明文 Web 服务"),
        (123, "UDP", "NTP", "网络时间同步"),
        (161, "UDP", "SNMP", "网络设备网管监控"),
        (389, "TCP/UDP", "LDAP", "AD 域 / 目录认证"),
        (443, "TCP", "HTTPS / SSL VPN", "加密 Web / 零信任网关 / SSL VPN"),
        (445, "TCP", "SMB", "Windows 文件共享（高危注意隔离）"),
        (514, "UDP", "Syslog", "日志外发"),
        (636, "TCP", "LDAPS", "加密目录认证"),
        (1433, "TCP", "MSSQL", "SQL Server 数据库"),
        (1521, "TCP", "Oracle", "Oracle 数据库"),
        (1812, "UDP", "RADIUS", "认证计费服务"),
        (3306, "TCP", "MySQL", "MySQL / MariaDB"),
        (3389, "TCP", "RDP", "Windows 远程桌面"),
        (4433, "TCP", "HTTPS-Alt", "常见安全设备管理口"),
        (5432, "TCP", "PostgreSQL", "PostgreSQL 数据库"),
        (6379, "TCP", "Redis", "Redis 缓存"),
        (6443, "TCP", "Kubernetes API", "K8s API Server"),
        (8080, "TCP", "HTTP-Alt", "Web 代理 / 应用服务"),
        (8443, "TCP", "HTTPS-Alt", "安全管理控制台"),
        (9200, "TCP", "Elasticsearch", "ES HTTP API")
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                SectionCard(title: "IPv4 子网 / CIDR 实时计算器", icon: "function") {
                    VStack(spacing: 12) {
                        HStack(spacing: 12) {
                            TextField("输入 IP 或 IP/掩码（如 10.100.82.205/24）", text: $vm.ipInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))

                            HStack(spacing: 6) {
                                Text("掩码位 /\(vm.prefixLength)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .frame(width: 82, alignment: .trailing)
                                Slider(value: Binding(
                                    get: { Double(vm.prefixLength) },
                                    set: { vm.prefixLength = Int($0) }
                                ), in: 8...32, step: 1)
                                .frame(width: 180)
                            }

                            HStack(spacing: 4) {
                                ForEach([16, 22, 24, 26, 28, 30, 32], id: \.self) { p in
                                    Button("/\(p)") { vm.prefixLength = p }
                                        .controlSize(.small)
                                }
                            }
                        }

                        if let d = details {
                            LazyVGrid(columns: [
                                GridItem(.flexible()),
                                GridItem(.flexible()),
                                GridItem(.flexible()),
                                GridItem(.flexible())
                            ], spacing: 10) {
                                MetricTile(title: "CIDR 表示", value: "\(d.network)/\(d.prefix)", subtitle: d.ipType)
                                MetricTile(title: "子网掩码", value: d.netmask, subtitle: "反掩码 \(d.wildcard)")
                                MetricTile(title: "可用主机范围", value: "\(d.firstUsable)", subtitle: "至 \(d.lastUsable)")
                                MetricTile(title: "可用主机数", value: "\(d.usableHosts)", subtitle: "总地址 \(d.totalAddresses) · 广播 \(d.broadcast)")
                            }
                            .textSelection(.enabled)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("IP 二进制:   \(d.binaryIP)")
                                Text("掩码二进制:  \(d.binaryMask)")
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                            .textSelection(.enabled)
                        } else {
                            Text("请输入合法的 IPv4 地址（例如 192.168.1.1 或 10.0.0.1/24）")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                SectionCard(
                    title: "运维常用端口速查表",
                    icon: "book.closed",
                    trailing: AnyView(
                        TextField("搜索端口或服务...", text: $vm.portSearch)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .controlSize(.small)
                    )
                ) {
                    let q = vm.portSearch
                    let filtered = commonPortsRef.filter { item in
                        q.isEmpty ||
                        "\(item.port)".contains(q) ||
                        item.service.localizedCaseInsensitiveContains(q) ||
                        item.note.localizedCaseInsensitiveContains(q)
                    }
                    VStack(spacing: 2) {
                        ForEach(filtered, id: \.port) { item in
                            HStack(spacing: 10) {
                                Text("\(item.port)")
                                    .fontWeight(.bold)
                                    .frame(width: 56, alignment: .trailing)
                                Text(item.proto)
                                    .foregroundStyle(.blue)
                                    .frame(width: 72, alignment: .leading)
                                Text(item.service)
                                    .fontWeight(.semibold)
                                    .frame(width: 145, alignment: .leading)
                                Text(item.note)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func toBinaryDots(_ val: UInt32) -> String {
        let octets = [
            (val >> 24) & 0xFF,
            (val >> 16) & 0xFF,
            (val >> 8) & 0xFF,
            val & 0xFF
        ]
        return octets.map { o in
            let s = String(o, radix: 2)
            return String(repeating: "0", count: max(0, 8 - s.count)) + s
        }.joined(separator: ".")
    }
}
