import SwiftUI

@MainActor
final class DNSCompareVM: ObservableObject {
    @Published var domainInput: String = "www.baidu.com"
    @Published var recordType: DNSRecordType = .A
    @Published var customDNSInput: String = ""
    @Published var isQuerying: Bool = false
    @Published var results: [DNSQueryResult] = []

    var hasFakeIPWarning: Bool {
        results.contains(where: \.containsFakeIP)
    }

    func runQuery(interfaceManager: InterfaceManager) {
        let domain = IPUtils.parseHostAndPort(domainInput).host
        guard !domain.isEmpty else { return }

        isQuerying = true
        results.removeAll()

        let cfg = interfaceManager.effectiveConfig()
        let rType = recordType

        var servers: [(name: String, ip: String, isSystem: Bool)] = [
            ("系统默认解析 (含 VPN/TUN)", "system", true)
        ]

        let custom = customDNSInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if IPUtils.isIPv4(custom) {
            servers.append(("自定义 DNS", custom, false))
        }

        if let dhcp = interfaceManager.activeBypassInterface?.dhcpDNS {
            for (idx, ip) in dhcp.enumerated() where IPUtils.isIPv4(ip) {
                if !servers.contains(where: { $0.ip == ip }) {
                    servers.append(("物理网卡 DHCP DNS #\(idx + 1)", ip, false))
                }
            }
        }

        let defaults: [(String, String)] = [
            ("阿里公共 DNS", "223.5.5.5"),
            ("腾讯 DNSPod", "119.29.29.29"),
            ("114 DNS", "114.114.114.114"),
            ("Google DNS", "8.8.8.8"),
            ("Cloudflare DNS", "1.1.1.1")
        ]
        for (name, ip) in defaults where !servers.contains(where: { $0.ip == ip }) {
            servers.append((name, ip, false))
        }

        let indexed = Array(servers.enumerated())

        Task {
            var collected: [(Int, DNSQueryResult)] = []
            await withTaskGroup(of: (Int, DNSQueryResult).self) { group in
                for (idx, srv) in indexed {
                    group.addTask {
                        if srv.isSystem {
                            let res = await BoundDNSResolver.querySystemAll(domain: domain, recordType: rType)
                            return (idx, res)
                        } else {
                            let res = await BoundDNSResolver.queryDNS(
                                domain: domain,
                                recordType: rType,
                                serverIP: srv.ip,
                                serverName: srv.name,
                                boundInterface: cfg.boundInterface,
                                timeout: 2.5
                            )
                            return (idx, res)
                        }
                    }
                }
                for await pair in group {
                    collected.append(pair)
                }
            }

            let ordered = collected.sorted(by: { $0.0 < $1.0 }).map(\.1)
            await MainActor.run {
                self.results = ordered
                self.isQuerying = false
            }
        }
    }

    func copyMarkdown() {
        var md = "### DNS 多源对比 — \(domainInput) (\(recordType.rawValue))\n\n| DNS 服务器 | 地址 | 路径 | 耗时(ms) | 解析结果 |\n| :--- | :--- | :--- | ---: | :--- |"
        for r in results {
            let rtt = r.rttMs.map { String(format: "%.1f", $0) } ?? "-"
            let vals = r.error ?? r.records.map { "\($0.type): \($0.value)\($0.isFakeIP ? " [Fake-IP]" : "")" }.joined(separator: "; ")
            md += "\n| \(r.serverName) | \(r.serverAddress) | \(r.queryMode) | \(rtt) | \(vals) |"
        }
        ExportHelper.copyToClipboard(md)
    }
}

struct DNSCompareView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var vm: DNSCompareVM

    var body: some View {
        VStack(spacing: 12) {
            SectionCard(title: "DNS 多源对比与 Fake-IP 识别", icon: "network.badge.shield.half.filled") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("输入要查询的域名（如 www.baidu.com / google.com）", text: $vm.domainInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { vm.runQuery(interfaceManager: interfaceManager) }

                        Picker("记录类型", selection: $vm.recordType) {
                            ForEach(DNSRecordType.allCases) { rt in
                                Text(rt.rawValue).tag(rt)
                            }
                        }
                        .frame(width: 112)

                        TextField("附加自定义 DNS（如内网 DNS）", text: $vm.customDNSInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 210)
                            .onSubmit { vm.runQuery(interfaceManager: interfaceManager) }

                        Button {
                            vm.runQuery(interfaceManager: interfaceManager)
                        } label: {
                            Label(vm.isQuerying ? "查询中..." : "多源并发查询", systemImage: "magnifyingglass")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.isQuerying || vm.domainInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack(spacing: 8) {
                        let cfg = interfaceManager.effectiveConfig()
                        StatusBadge(
                            text: cfg.boundInterface != nil ? "已绕过 TUN：通过 \(cfg.boundInterface!) 直连查询" : "不绕过 TUN：跟随系统路由查询",
                            color: cfg.boundInterface != nil ? .green : .orange,
                            icon: cfg.boundInterface != nil ? "bolt.shield.fill" : "shield.lefthalf.filled"
                        )
                        if vm.hasFakeIPWarning {
                            StatusBadge(text: "检测到 Fake-IP (198.18.0.0/15) 劫持", color: .orange, icon: "exclamationmark.triangle.fill")
                        }
                        Spacer()
                        Button("复制对比结果") {
                            vm.copyMarkdown()
                        }
                        .controlSize(.small)
                        .disabled(vm.results.isEmpty)
                    }
                }
            }

            SectionCard(title: "各 DNS 服务器解析对比", icon: "list.bullet.indent") {
                if vm.results.isEmpty {
                    VStack(spacing: 8) {
                        Text("同时对比「系统默认解析（含 VPN/TUN）」与多个权威/公共/内网 DNS（通过物理网卡直连），一眼识别 DNS 污染、分流差异与 Clash Fake-IP。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(vm.results) { r in
                                dnsResultCard(r)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .padding(14)
    }

    private func dnsResultCard(_ r: DNSQueryResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(r.serverName)
                    .font(.system(size: 13, weight: .semibold))
                Text(r.serverAddress)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                StatusBadge(text: r.queryMode, color: r.queryMode.contains("直连") ? .green : .orange)
                if r.containsFakeIP {
                    StatusBadge(text: "Fake-IP", color: .orange, icon: "exclamationmark.triangle.fill")
                }
                Spacer()
                if let rtt = r.rttMs {
                    let rttColor: Color = rtt < 40 ? .green : (rtt < 120 ? .primary : .orange)
                    Text(String(format: "%.1f ms", rtt))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(rttColor)
                }
            }

            if let err = r.error {
                Text(err)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.red)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(r.records.enumerated()), id: \.offset) { _, rec in
                        HStack(spacing: 8) {
                            Text(rec.type)
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                .frame(width: 52)
                            Text(rec.value)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(rec.isFakeIP ? Color.orange : Color.primary)
                                .textSelection(.enabled)
                            if rec.isFakeIP {
                                Text("(TUN Fake-IP)")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            } else if rec.type == "A" {
                                Text(IPUtils.classifyIP(rec.value))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if rec.ttl > 0 {
                                Text("TTL \(rec.ttl)s")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(r.containsFakeIP ? Color.orange.opacity(0.07) : Color.primary.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(r.containsFakeIP ? Color.orange.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 0.7)
        )
    }
}
