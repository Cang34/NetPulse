import SwiftUI

@MainActor
final class TracerouteVM: ObservableObject {
    @Published var targetInput: String = "223.5.5.5"
    @Published var maxHops: Int = 20
    @Published var continuousMTR: Bool = false

    @Published var isRunning: Bool = false
    @Published var roundCount: Int = 0
    @Published var resolvedIP: String = ""
    @Published var activePathLabel: String = ""
    @Published var hops: [Int: TracerouteHop] = [:]
    @Published var errorMsg: String? = nil

    private var traceTask: Task<Void, Never>? = nil

    var sortedHops: [TracerouteHop] {
        hops.values.sorted(by: { $0.ttl < $1.ttl })
    }

    var maxObservedRtt: Double {
        max(10.0, sortedHops.compactMap(\.avgMs).max() ?? 50.0)
    }

    func startTrace(interfaceManager: InterfaceManager) {
        stopTrace()
        errorMsg = nil
        hops.removeAll()
        roundCount = 0

        let rawHost = IPUtils.parseHostAndPort(targetInput).host
        guard !rawHost.isEmpty else { return }

        let routing = interfaceManager.effectiveConfig()
        activePathLabel = routing.modeLabel
        isRunning = true

        let hopsLimit = maxHops
        let isMTR = continuousMTR

        traceTask = Task {
            let dns = await BoundDNSResolver.resolveHost(rawHost, routing: routing, timeout: 2.5)
            guard let ip = dns.ip else {
                await MainActor.run {
                    self.errorMsg = dns.error ?? "解析目标域名失败"
                    self.isRunning = false
                }
                return
            }

            await MainActor.run {
                self.resolvedIP = ip
            }

            repeat {
                if Task.isCancelled { break }
                await TracerouteEngine.runSinglePass(
                    targetIP: ip,
                    maxHops: hopsLimit,
                    waitSeconds: 1,
                    boundInterface: routing.boundInterface
                ) { event in
                    Task { @MainActor in
                        self.mergeHopEvent(event)
                    }
                }
                await MainActor.run {
                    self.roundCount += 1
                }
                if isMTR && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
            } while isMTR && !Task.isCancelled

            await MainActor.run {
                self.isRunning = false
            }
        }
    }

    private func mergeHopEvent(_ ev: TracerouteEngine.HopEvent) {
        var existing = hops[ev.ttl] ?? TracerouteHop(
            ttl: ev.ttl,
            ip: ev.ip ?? "*",
            sent: 0,
            received: 0,
            lastMs: nil,
            minMs: nil,
            maxMs: nil,
            sumMs: 0,
            tag: ev.ip.map { IPUtils.classifyIP($0) } ?? "无响应(限速/丢弃)"
        )

        existing.sent += 1
        if let ip = ev.ip {
            existing.ip = ip
            existing.tag = IPUtils.classifyIP(ip)
        }
        if let rtt = ev.rttMs {
            existing.received += 1
            existing.lastMs = rtt
            existing.sumMs += rtt
            existing.minMs = existing.minMs.map { min($0, rtt) } ?? rtt
            existing.maxMs = existing.maxMs.map { max($0, rtt) } ?? rtt
        } else {
            existing.lastMs = nil
        }

        hops[ev.ttl] = existing
    }

    func stopTrace() {
        traceTask?.cancel()
        traceTask = nil
        isRunning = false
    }

    func copyMarkdown() {
        var md = "### 路由追踪结果 — \(targetInput) (\(resolvedIP)) [\(activePathLabel)]\n\n"
        md += "| 跳数 | 节点 IP | 类型 | 丢包率 | 发/收 | 平均(ms) | 最小/最大(ms) |\n| ---: | :--- | :--- | ---: | ---: | ---: | ---: |"
        for h in sortedHops {
            let avg = h.avgMs.map { String(format: "%.1f", $0) } ?? "*"
            let mm = "\(h.minMs.map { String(format: "%.1f", $0) } ?? "-") / \(h.maxMs.map { String(format: "%.1f", $0) } ?? "-")"
            md += "\n| \(h.ttl) | \(h.ip) | \(h.tag) | \(String(format: "%.0f%%", h.lossPercent)) | \(h.sent)/\(h.received) | \(avg) | \(mm) |"
        }
        ExportHelper.copyToClipboard(md)
    }
}

struct TracerouteView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var vm: TracerouteVM

    var body: some View {
        VStack(spacing: 12) {
            SectionCard(title: "路由追踪与持续 MTR 诊断", icon: "point.topleft.down.to.point.bottomright.curvepath") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("输入目标 IP 或域名（如 223.5.5.5 / baidu.com）", text: $vm.targetInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { vm.startTrace(interfaceManager: interfaceManager) }

                        Picker("最大跳数", selection: $vm.maxHops) {
                            Text("15 跳").tag(15)
                            Text("20 跳").tag(20)
                            Text("30 跳").tag(30)
                        }
                        .frame(width: 118)

                        Toggle("持续 MTR 模式", isOn: $vm.continuousMTR)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help("循环执行路由探测，持续统计每一跳的丢包率与延迟波动")

                        if vm.isRunning {
                            Button(role: .destructive) {
                                vm.stopTrace()
                            } label: {
                                Label("停止", systemImage: "stop.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        } else {
                            Button {
                                vm.startTrace(interfaceManager: interfaceManager)
                            } label: {
                                Label(vm.continuousMTR ? "启动 MTR" : "开始追踪", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(vm.targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    HStack(spacing: 12) {
                        if !vm.resolvedIP.isEmpty {
                            StatusBadge(text: "目标 IP: \(vm.resolvedIP)", color: IPUtils.isFakeIP(vm.resolvedIP) ? .orange : .blue)
                        }
                        if !vm.activePathLabel.isEmpty {
                            StatusBadge(text: vm.activePathLabel, color: vm.activePathLabel.contains("绕过") ? .green : .orange)
                        }
                        if vm.roundCount > 0 {
                            StatusBadge(text: "已完成轮次: \(vm.roundCount)", color: .secondary)
                        }
                        Spacer()
                        Button("复制表格") {
                            vm.copyMarkdown()
                        }
                        .controlSize(.small)
                        .disabled(vm.sortedHops.isEmpty)
                    }

                    if let err = vm.errorMsg {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            SectionCard(title: "路径跳数明细", icon: "list.number") {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("跳数").frame(width: 44, alignment: .trailing)
                        Text("节点 IP").frame(width: 145, alignment: .leading)
                        Text("类型").frame(width: 108, alignment: .leading)
                        Text("丢包率").frame(width: 68, alignment: .trailing)
                        Text("发/收").frame(width: 60, alignment: .trailing)
                        Text("最新").frame(width: 72, alignment: .trailing)
                        Text("平均").frame(width: 72, alignment: .trailing)
                        Text("最小 / 最大").frame(width: 110, alignment: .trailing)
                        Text("延迟分布").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

                    if vm.sortedHops.isEmpty {
                        Text(vm.isRunning ? "正在逐跳发送探测包..." : "点击上方「开始追踪」查看完整路由路径，勾选「持续 MTR 模式」可持续统计每跳抖动与丢包")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach(vm.sortedHops) { hop in
                                    hopRow(hop)
                                }
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
            }
        }
        .padding(14)
    }

    private func hopRow(_ hop: TracerouteHop) -> some View {
        let isTarget = hop.ip == vm.resolvedIP
        let ipColor: Color = hop.ip == "*" ? .secondary : (isTarget ? .green : .primary)
        let lossColor: Color = hop.lossPercent == 0 ? .green : (hop.lossPercent >= 100 ? .secondary : .red)

        return HStack(spacing: 8) {
            Text("\(hop.ttl)")
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)

            Text(hop.ip)
                .fontWeight(isTarget ? .bold : .regular)
                .foregroundStyle(ipColor)
                .frame(width: 145, alignment: .leading)

            Text(hop.tag)
                .font(.system(size: 10.5))
                .foregroundStyle(hop.tag.contains("Fake-IP") ? Color.orange : Color.secondary)
                .frame(width: 108, alignment: .leading)

            Text(String(format: "%.0f%%", hop.lossPercent))
                .foregroundStyle(lossColor)
                .frame(width: 68, alignment: .trailing)

            Text("\(hop.sent)/\(hop.received)")
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)

            Text(hop.lastMs.map { String(format: "%.1f ms", $0) } ?? "*")
                .frame(width: 72, alignment: .trailing)

            Text(hop.avgMs.map { String(format: "%.1f ms", $0) } ?? "-")
                .fontWeight(.medium)
                .frame(width: 72, alignment: .trailing)

            Text("\(hop.minMs.map { String(format: "%.1f", $0) } ?? "-") / \(hop.maxMs.map { String(format: "%.1f", $0) } ?? "-")")
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .trailing)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 7)
                    if let avg = hop.avgMs {
                        let ratio = min(1.0, max(0.03, avg / vm.maxObservedRtt))
                        let barColor: Color = avg < 30 ? .green : (avg < 100 ? .blue : .orange)
                        Capsule()
                            .fill(barColor)
                            .frame(width: geo.size.width * ratio, height: 7)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, minHeight: 16)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isTarget ? Color.green.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        .textSelection(.enabled)
    }
}
