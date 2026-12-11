import SwiftUI

@MainActor
final class HTTPTLSVM: ObservableObject {
    @Published var urlInput: String = "https://www.baidu.com"
    @Published var followRedirects: Bool = true
    @Published var ignoreCertErrors: Bool = false
    @Published var timeoutSec: Double = 8.0

    @Published var isLoading: Bool = false
    @Published var result: HTTPTLSResult? = nil

    func runInspect(interfaceManager: InterfaceManager) {
        isLoading = true
        let cfg = interfaceManager.effectiveConfig()
        let tunIPs = Set(interfaceManager.activeTUNInterfaces.compactMap(\.ipv4))
        let target = urlInput
        let follow = followRedirects
        let insecure = ignoreCertErrors
        let timeout = timeoutSec

        Task {
            let r = await HTTPTLSEngine.inspect(
                rawURL: target,
                timeout: timeout,
                followRedirects: follow,
                ignoreCertErrors: insecure,
                routing: cfg,
                tunIPCheck: { ip in
                    guard let ip = ip else { return false }
                    return IPUtils.isFakeIP(ip) || tunIPs.contains(ip)
                }
            )
            await MainActor.run {
                self.result = r
                self.isLoading = false
            }
        }
    }
}

struct HTTPTLSView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var vm: HTTPTLSVM

    var body: some View {
        VStack(spacing: 12) {
            SectionCard(title: "HTTP(S) 分段耗时与 TLS 证书检测", icon: "lock.shield") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("输入 URL（如 https://www.baidu.com 或 https://10.0.0.1:4433）", text: $vm.urlInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { vm.runInspect(interfaceManager: interfaceManager) }

                        Button {
                            vm.runInspect(interfaceManager: interfaceManager)
                        } label: {
                            Label(vm.isLoading ? "检测中..." : "开始检测", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.isLoading || vm.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack(spacing: 14) {
                        Toggle("跟随 3xx 重定向 (-L)", isOn: $vm.followRedirects)
                            .toggleStyle(.checkbox)
                        Toggle("忽略自签名证书错误 (-k，内网设备常用)", isOn: $vm.ignoreCertErrors)
                            .toggleStyle(.checkbox)
                        Spacer()
                        let cfg = interfaceManager.effectiveConfig()
                        StatusBadge(
                            text: cfg.boundInterface != nil ? "已绕过 TUN (\(cfg.boundInterface!) 直连)" : "不绕过 TUN (跟随系统)",
                            color: cfg.boundInterface != nil ? .green : .orange,
                            icon: cfg.boundInterface != nil ? "bolt.shield.fill" : "shield.lefthalf.filled"
                        )
                    }
                    .font(.caption)
                }
            }

            if let r = vm.result {
                ScrollView {
                    VStack(spacing: 12) {
                        if let err = r.error {
                            SectionCard(title: "检测失败", icon: "exclamationmark.triangle.fill") {
                                Text(err)
                                    .font(.system(.body, design: .monospaced))
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        HStack(spacing: 10) {
                            MetricTile(
                                title: "HTTP 状态",
                                value: r.statusCode > 0 ? "\(r.statusCode)" : "失败",
                                subtitle: r.httpVersion.isEmpty ? nil : "HTTP/\(r.httpVersion)",
                                accent: (200...399).contains(r.statusCode) ? .green : .red
                            )
                            MetricTile(
                                title: "总耗时",
                                value: String(format: "%.1f ms", r.totalMs),
                                subtitle: "响应体 \(ByteCountFormatter.string(fromByteCount: Int64(r.downloadBytes), countStyle: .file))"
                            )
                            MetricTile(
                                title: "远端 IP",
                                value: r.resolvedIP.isEmpty ? "-" : r.resolvedIP,
                                subtitle: r.isFakeIP ? "警告: TUN Fake-IP" : IPUtils.classifyIP(r.resolvedIP),
                                accent: r.isFakeIP ? .orange : .primary
                            )
                            MetricTile(
                                title: "本机出口源 IP",
                                value: r.localIP.isEmpty ? "-" : r.localIP,
                                subtitle: r.usedTUN ? "经过 VPN/TUN" : (r.boundInterface.map { "直连 \($0)" } ?? "物理直连"),
                                accent: r.usedTUN ? .orange : .green
                            )
                        }

                        SectionCard(title: "全链路分段耗时瀑布图", icon: "chart.bar.xaxis") {
                            let total = max(1.0, r.dnsMs + r.tcpMs + r.tlsMs + r.ttfbMs + r.transferMs)
                            VStack(spacing: 8) {
                                waterfallRow(label: "DNS 解析", ms: r.dnsMs, startOffset: 0, total: total, color: .cyan)
                                waterfallRow(label: "TCP 建连", ms: r.tcpMs, startOffset: r.dnsMs, total: total, color: .blue)
                                waterfallRow(label: "TLS 握手", ms: r.tlsMs, startOffset: r.dnsMs + r.tcpMs, total: total, color: .purple)
                                waterfallRow(label: "首字节 (TTFB)", ms: r.ttfbMs, startOffset: r.dnsMs + r.tcpMs + r.tlsMs, total: total, color: .green)
                                waterfallRow(label: "内容传输", ms: r.transferMs, startOffset: r.dnsMs + r.tcpMs + r.tlsMs + r.ttfbMs, total: total, color: .orange)
                            }
                        }

                        if let tls = r.tlsInfo {
                            SectionCard(
                                title: "TLS 协议与服务器证书",
                                icon: "checkmark.seal.fill",
                                trailing: AnyView(certDaysBadge(tls.daysRemaining))
                            ) {
                                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                                    certRow("TLS 协议 / 套件", "\(tls.protocolVersion)  ·  \(tls.cipherSuite)")
                                    certRow("证书主体 (CN)", tls.commonName)
                                    certRow("完整 Subject", tls.subject)
                                    certRow("颁发机构 (Issuer)", tls.issuer)
                                    certRow("生效时间", tls.startDateRaw)
                                    certRow("过期时间", tls.expireDateRaw)
                                    if !tls.sanMatch.isEmpty {
                                        certRow("域名匹配 (SAN)", tls.sanMatch)
                                    }
                                    certRow("校验状态", tls.verifyStatus)
                                }
                                .textSelection(.enabled)
                            }
                        }

                        if !r.redirectChain.isEmpty {
                            SectionCard(title: "重定向链路 (\(r.redirectChain.count) 跳)", icon: "arrow.uturn.right") {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("起始: \(r.url)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    ForEach(Array(r.redirectChain.enumerated()), id: \.offset) { idx, loc in
                                        Text("→ #\(idx + 1): \(loc)")
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        if !r.headers.isEmpty {
                            SectionCard(title: "响应头 (Response Headers)", icon: "doc.plaintext") {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(r.headers.enumerated()), id: \.offset) { _, pair in
                                        HStack(alignment: .top, spacing: 8) {
                                            Text(pair.0)
                                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 170, alignment: .trailing)
                                            Text(pair.1)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                Spacer()
                Text("输入任意 HTTP/HTTPS 地址即可拆解 DNS / TCP / TLS / TTFB 分段耗时并检查 SSL 证书有效期与合规性")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14)
    }

    private func waterfallRow(label: String, ms: Double, startOffset: Double, total: Double, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 98, alignment: .trailing)

            GeometryReader { geo in
                let startFrac = min(1.0, startOffset / total)
                let widthFrac = min(1.0 - startFrac, max(ms > 0 ? 0.015 : 0.0, ms / total))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.05))
                        .frame(height: 14)
                    if ms > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(color.opacity(0.85))
                            .frame(width: max(4, geo.size.width * widthFrac), height: 14)
                            .offset(x: geo.size.width * startFrac)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 18)

            Text(String(format: "%.1f ms", ms))
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .frame(width: 74, alignment: .trailing)
        }
    }

    private func certRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func certDaysBadge(_ days: Int?) -> some View {
        if let d = days {
            if d < 0 {
                StatusBadge(text: "已过期 \(-d) 天", color: .red, icon: "xmark.octagon.fill")
            } else if d <= 30 {
                StatusBadge(text: "即将到期：剩余 \(d) 天", color: .orange, icon: "exclamationmark.triangle.fill")
            } else {
                StatusBadge(text: "证书有效：剩余 \(d) 天", color: .green, icon: "checkmark.seal.fill")
            }
        }
    }
}
