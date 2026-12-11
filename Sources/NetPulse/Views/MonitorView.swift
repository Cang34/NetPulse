import SwiftUI
import Charts

@MainActor
final class MonitorInputVM: ObservableObject {
    @Published var hostInput: String = ""
    @Published var portInput: String = "443"
    @Published var selectedProto: ProbeProtocol = .tcp
    @Published var intervalSec: Double = 1.0
    @Published var timeoutSec: Double = 2.0
}

@MainActor
final class MonitorDetailUIState: ObservableObject {
    @Published var showFailuresOnly: Bool = false
    @Published var chartWindow: Int = 60
    @Published var copiedFeedback: Bool = false
}

struct MonitorView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @EnvironmentObject var monitorStore: MonitorStore
    @StateObject private var form = MonitorInputVM()

    var body: some View {
        VStack(spacing: 0) {
            quickAddBar
            Divider()

            if monitorStore.targets.isEmpty {
                emptyQuickStartView
            } else {
                // Fixed-width queue + flexible detail pane (never squeezes or wraps like HSplitView)
                HStack(spacing: 0) {
                    targetListSidebar
                        .frame(width: 228)

                    Divider()

                    if let target = monitorStore.selectedTarget {
                        MonitorDetailPane(target: target)
                            .id(target.id)
                            .frame(minWidth: 580, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    // MARK: - Top Input Bar

    private var quickAddBar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $form.selectedProto) {
                ForEach(ProbeProtocol.allCases) { p in
                    Text(p.rawValue).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 112)
            .fixedSize()

            TextField(
                form.selectedProto == .tcp
                    ? "目标 IP / 域名（支持 10.0.0.1:443 或 baidu.com）"
                    : "目标 IP / 域名（如 192.168.1.1 或 223.5.5.5）",
                text: $form.hostInput
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            .frame(minWidth: 180)
            .onSubmit { addSingle() }

            if form.selectedProto == .tcp {
                HStack(spacing: 4) {
                    Text("端口")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    TextField("443", text: $form.portInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 66)
                        .onSubmit { addSingle() }
                }
                .fixedSize()
            }

            Picker("间隔", selection: $form.intervalSec) {
                Text("0.5s").tag(0.5)
                Text("1s").tag(1.0)
                Text("2s").tag(2.0)
                Text("5s").tag(5.0)
            }
            .frame(width: 94)
            .fixedSize()
            .help("探测间隔")

            Picker("超时", selection: $form.timeoutSec) {
                Text("1s").tag(1.0)
                Text("2s").tag(2.0)
                Text("3s").tag(3.0)
                Text("5s").tag(5.0)
            }
            .frame(width: 94)
            .fixedSize()
            .help("单次超时时间")

            Button {
                addSingle()
            } label: {
                Label("开始探测", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .disabled(form.hostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.background)
    }

    // MARK: - Empty Quick-Start State

    private var emptyQuickStartView: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("持续端口与链路监控（TCPing / ICMP Ping）")
                    .font(.title2.bold())
                Text("支持多目标并发持续探测、实时延迟折线图、异常记录筛选；通过右上角或左下角「绕过 VPN TUN」开关随时切换物理直连或系统路由。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 165, maximum: 205), spacing: 12)],
                spacing: 12
            ) {
                quickTemplateButton(
                    title: "阿里 DNS 443",
                    subtitle: "223.5.5.5:443 · TCP",
                    icon: "bolt.shield.fill",
                    color: .green
                ) {
                    monitorStore.addTarget(
                        rawInput: "223.5.5.5", portOverride: 443, proto: .tcp,
                        interval: 1.0, timeout: 2.0, interfaceManager: interfaceManager
                    )
                }

                quickTemplateButton(
                    title: "百度 HTTPS 443",
                    subtitle: "baidu.com:443 · TCP",
                    icon: "globe",
                    color: .blue
                ) {
                    monitorStore.addTarget(
                        rawInput: "baidu.com", portOverride: 443, proto: .tcp,
                        interval: 1.0, timeout: 2.0, interfaceManager: interfaceManager
                    )
                }

                if let gw = interfaceManager.primaryPhysicalInterface?.gateway {
                    quickTemplateButton(
                        title: "物理网关 Ping",
                        subtitle: "\(gw) · ICMP",
                        icon: "wifi.router",
                        color: .teal
                    ) {
                        monitorStore.addTarget(
                            rawInput: gw, portOverride: 0, proto: .icmp,
                            interval: 1.0, timeout: 2.0, interfaceManager: interfaceManager
                        )
                    }
                }

                quickTemplateButton(
                    title: "公网 1.1.1.1:443",
                    subtitle: "1.1.1.1:443 · TCP",
                    icon: "network",
                    color: .orange
                ) {
                    monitorStore.addTarget(
                        rawInput: "1.1.1.1", portOverride: 443, proto: .tcp,
                        interval: 1.0, timeout: 2.0, interfaceManager: interfaceManager
                    )
                }
            }
            .frame(maxWidth: 780)
            .padding(.horizontal, 24)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func quickTemplateButton(title: String, subtitle: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Left Multi-Target Queue

    private var targetListSidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("监控队列 (\(monitorStore.targets.count))")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    monitorStore.startAll(interfaceManager: interfaceManager)
                } label: {
                    Image(systemName: "play.circle")
                }
                .buttonStyle(.borderless)
                .help("全部开始")

                Button {
                    monitorStore.stopAll()
                } label: {
                    Image(systemName: "stop.circle")
                }
                .buttonStyle(.borderless)
                .help("全部停止")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.background.secondary)

            Divider()

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(monitorStore.targets) { target in
                        MonitorTargetRow(
                            target: target,
                            isSelected: monitorStore.selectedTarget?.id == target.id,
                            onSelect: { monitorStore.selectedTargetID = target.id },
                            onDelete: { monitorStore.removeTarget(target) }
                        )
                    }
                }
                .padding(8)
            }
        }
        .background(.background)
    }

    private func addSingle() {
        let port = Int(form.portInput.trimmingCharacters(in: .whitespaces)) ?? 443
        monitorStore.addTarget(
            rawInput: form.hostInput,
            portOverride: port,
            proto: form.selectedProto,
            interval: form.intervalSec,
            timeout: form.timeoutSec,
            interfaceManager: interfaceManager
        )
        form.hostInput = ""
    }
}

// MARK: - Target Row

private struct MonitorTargetRow: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var target: MonitorTarget
    let isSelected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                Text(target.displayTarget)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(target.proto.rawValue)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
            }

            HStack(spacing: 6) {
                if let latest = target.latestSample {
                    if let rtt = latest.rttMs, latest.status.isReachable {
                        Text(String(format: "%.1f ms", rtt))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                    } else {
                        Text(latest.status.rawValue)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(latest.status.color)
                            .lineLimit(1)
                    }
                } else {
                    Text(target.isRunning ? "探测中..." : "已暂停")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text("·")
                    .foregroundStyle(.tertiary)

                Text(String(format: "丢包 %.0f%%", target.lossPercent))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(target.lossPercent > 0 ? Color.red : Color.secondary)
                    .lineLimit(1)

                Spacer()

                Button {
                    if target.isRunning { target.stop() } else { target.start(interfaceManager: interfaceManager) }
                } label: {
                    Image(systemName: target.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 10))
                }
                .buttonStyle(.borderless)

                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.06), lineWidth: 0.8)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var statusDotColor: Color {
        guard let latest = target.latestSample else {
            return target.isRunning ? .blue : .secondary
        }
        return latest.status.color
    }
}

// MARK: - Detail Dashboard for Selected Monitor

private struct MonitorDetailPane: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var target: MonitorTarget
    @StateObject private var ui = MonitorDetailUIState()

    private var displayedLogs: [ProbeSample] {
        let base = ui.showFailuresOnly ? target.samples.filter { !$0.status.isReachable } : target.samples
        return Array(base.suffix(200).reversed())
    }

    private var chartSamples: [ProbeSample] {
        Array(target.samples.suffix(ui.chartWindow))
    }

    var body: some View {
        VStack(spacing: 12) {
            headerBar
            kpiRow
            chartCard
            logsCard
        }
        .padding(14)
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(target.displayTarget)
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .textSelection(.enabled)

                    StatusBadge(text: target.proto == .tcp ? "TCPing" : "ICMP Ping", color: .blue)

                    if let ip = target.lastResolvedIP, ip != target.host {
                        Text("→ \(ip)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                }

                if target.totalSent > 0 {
                    RoutingPathPill(
                        usedTUN: target.lastUsedTUN,
                        isFakeIP: target.lastIsFakeIP,
                        interfaceName: target.lastLocalInterface,
                        localIP: target.lastLocalIP
                    )
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                Button {
                    if target.isRunning {
                        target.stop()
                    } else {
                        target.start(interfaceManager: interfaceManager)
                    }
                } label: {
                    Label(target.isRunning ? "暂停" : "继续", systemImage: target.isRunning ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(target.isRunning ? .orange : .green)
                .controlSize(.small)

                Button("清空") {
                    target.clearHistory()
                }
                .controlSize(.small)

                Menu {
                    Button("复制 Markdown 报告") {
                        ExportHelper.copyToClipboard(target.exportMarkdown())
                        ui.copiedFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ui.copiedFeedback = false }
                    }
                    Button("导出 CSV 文件...") {
                        let safe = target.displayTarget.replacingOccurrences(of: ":", with: "_")
                        ExportHelper.saveTextFile(content: target.exportCSV(), defaultFilename: "netpulse_\(safe).csv", fileExtension: "csv")
                    }
                    Button("导出 Markdown 报告...") {
                        let safe = target.displayTarget.replacingOccurrences(of: ":", with: "_")
                        ExportHelper.saveTextFile(content: target.exportMarkdown(), defaultFilename: "netpulse_\(safe).md", fileExtension: "md")
                    }
                } label: {
                    Label(ui.copiedFeedback ? "已复制" : "导出", systemImage: ui.copiedFeedback ? "checkmark" : "square.and.arrow.up")
                }
                .controlSize(.small)
            }
            .fixedSize()
        }
    }

    private var kpiRow: some View {
        let latest = target.latestSample
        return HStack(spacing: 10) {
            MetricTile(
                title: "当前状态",
                value: latest?.status.rawValue ?? (target.isRunning ? "探测中" : "就绪"),
                subtitle: target.isRunning ? "每 \(String(format: "%.1f", target.intervalSeconds))s 探测" : "已停止",
                accent: latest?.status.color ?? .secondary
            )
            MetricTile(
                title: "最新延迟",
                value: latest?.rttMs.map { String(format: "%.2f ms", $0) } ?? "-",
                subtitle: target.lastLocalIP.map { "源 \($0)" } ?? "等待响应",
                accent: .primary
            )
            MetricTile(
                title: "平均延迟",
                value: target.avgMs.map { String(format: "%.2f ms", $0) } ?? "-",
                subtitle: "最小 \(target.minMs.map { String(format: "%.1f", $0) } ?? "-") / 最大 \(target.maxMs.map { String(format: "%.1f", $0) } ?? "-")"
            )
            MetricTile(
                title: "丢包率",
                value: String(format: "%.1f%%", target.lossPercent),
                subtitle: "成功 \(target.totalSuccess) / 共 \(target.totalSent)",
                accent: target.lossPercent == 0 ? .green : (target.lossPercent < 10 ? .orange : .red)
            )
            MetricTile(
                title: "最大连败",
                value: "\(target.maxConsecutiveFailures) 次",
                subtitle: target.consecutiveFailures > 0 ? "当前连败 \(target.consecutiveFailures)" : "链路稳定",
                accent: target.consecutiveFailures > 0 ? .red : .primary
            )
        }
    }

    private var chartCard: some View {
        SectionCard(
            title: "实时延迟趋势",
            icon: "chart.xyaxis.line",
            trailing: AnyView(
                Picker("", selection: $ui.chartWindow) {
                    Text("最近 30 次").tag(30)
                    Text("最近 60 次").tag(60)
                    Text("最近 120 次").tag(120)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .controlSize(.small)
            )
        ) {
            if chartSamples.isEmpty {
                Text("等待首次探测数据...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                Chart {
                    ForEach(chartSamples) { s in
                        if let rtt = s.rttMs, s.status.isReachable {
                            AreaMark(
                                x: .value("序号", s.seq),
                                y: .value("延迟(ms)", rtt)
                            )
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .interpolationMethod(.monotone)

                            LineMark(
                                x: .value("序号", s.seq),
                                y: .value("延迟(ms)", rtt)
                            )
                            .foregroundStyle(s.usedTUN ? Color.orange : Color.accentColor)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.monotone)
                        } else {
                            PointMark(
                                x: .value("序号", s.seq),
                                y: .value("延迟(ms)", 0)
                            )
                            .foregroundStyle(.red)
                            .symbol(.cross)
                            .symbolSize(55)
                        }
                    }

                    if let avg = target.avgMs {
                        RuleMark(y: .value("均值", avg))
                            .foregroundStyle(.secondary.opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .annotation(position: .top, alignment: .trailing) {
                                Text(String(format: "Avg %.1f ms", avg))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .chartYAxisLabel("ms", position: .trailing)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let seq = value.as(Int.self) {
                                Text("#\(seq)").font(.system(size: 10, design: .monospaced))
                            }
                        }
                    }
                }
                .frame(height: 165)
            }
        }
    }

    private var logsCard: some View {
        SectionCard(
            title: "探测记录明细",
            icon: "list.bullet.rectangle",
            trailing: AnyView(
                Toggle("仅看失败/异常", isOn: $ui.showFailuresOnly)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            )
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("#").frame(width: 38, alignment: .trailing)
                    Text("时间").frame(width: 64, alignment: .leading)
                    Text("状态").frame(width: 66, alignment: .leading)
                    Text("延迟").frame(width: 72, alignment: .trailing)
                    Text("目标 IP").frame(width: 112, alignment: .leading)
                    Text("本机源 IP").frame(width: 112, alignment: .leading)
                    Text("路径").frame(width: 64, alignment: .leading)
                    Text("说明").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(displayedLogs) { s in
                            HStack(spacing: 8) {
                                Text("\(s.seq)")
                                    .frame(width: 38, alignment: .trailing)
                                    .foregroundStyle(.secondary)
                                Text(s.formattedTime)
                                    .frame(width: 64, alignment: .leading)
                                Text(s.status.rawValue)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(s.status.color)
                                    .frame(width: 66, alignment: .leading)
                                Text(s.rttMs.map { String(format: "%.2f ms", $0) } ?? "-")
                                    .frame(width: 72, alignment: .trailing)
                                Text(s.resolvedIP ?? "-")
                                    .frame(width: 112, alignment: .leading)
                                    .foregroundStyle(s.isFakeIP ? Color.orange : Color.primary)
                                Text(s.localIP ?? "-")
                                    .frame(width: 112, alignment: .leading)
                                    .foregroundStyle(.secondary)
                                Text(s.isFakeIP ? "Fake-IP" : (s.usedTUN ? "TUN" : (s.localInterface ?? "直连")))
                                    .foregroundStyle(s.usedTUN || s.isFakeIP ? Color.orange : Color.green)
                                    .frame(width: 64, alignment: .leading)
                                Text(s.detail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .foregroundStyle(.secondary)
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(s.status.isReachable ? Color.clear : Color.red.opacity(0.06))
                            .textSelection(.enabled)
                        }
                    }
                }
                .frame(minHeight: 130, maxHeight: .infinity)
            }
        }
    }
}
