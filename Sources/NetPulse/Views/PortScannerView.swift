import SwiftUI

@MainActor
final class PortScannerVM: ObservableObject {
    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部"
        case openOnly = "仅开放 (通)"
        case reachable = "通 + 被拒(主机存活)"
        case failedOnly = "超时/不可达"
        var id: String { rawValue }
    }

    @Published var targetInput: String = "223.5.5.5"
    @Published var portsInput: String = "22,53,80,443,3389,8080,8443"
    @Published var timeoutSec: Double = 1.5
    @Published var concurrency: Int = 48

    @Published var isScanning: Bool = false
    @Published var totalJobs: Int = 0
    @Published var completedJobs: Int = 0
    @Published var results: [PortScanResult] = []
    @Published var errorMsg: String? = nil
    @Published var filterMode: FilterMode = .openOnly

    private var scanTask: Task<Void, Never>? = nil

    var filteredResults: [PortScanResult] {
        let sorted = results.sorted { a, b in
            if a.host != b.host { return a.host.localizedStandardCompare(b.host) == .orderedAscending }
            return a.port < b.port
        }
        switch filterMode {
        case .all: return sorted
        case .openOnly: return sorted.filter { $0.status == .open }
        case .reachable: return sorted.filter { $0.status == .open || $0.status == .refused }
        case .failedOnly: return sorted.filter { $0.status == .timeout || $0.status == .unreachable || $0.status == .dnsError }
        }
    }

    var openCount: Int { results.filter { $0.status == .open }.count }
    var refusedCount: Int { results.filter { $0.status == .refused }.count }
    var timeoutCount: Int { results.filter { $0.status == .timeout || $0.status == .unreachable }.count }

    func startScan(interfaceManager: InterfaceManager) {
        stopScan()
        errorMsg = nil

        let expanded = PortScannerEngine.expandTargets(targetInput)
        if let err = expanded.error {
            errorMsg = err
            return
        }
        let ports = PortScannerEngine.parsePorts(portsInput)
        guard !ports.isEmpty else {
            errorMsg = "请至少输入一个有效端口 (1-65535)"
            return
        }

        let total = expanded.targets.count * ports.count
        if total > 15000 {
            errorMsg = "单次扫描任务数 (\(total)) 过多，请缩小网段或端口范围（上限 15,000）"
            return
        }

        results.removeAll()
        totalJobs = total
        completedJobs = 0
        isScanning = true
        filterMode = (expanded.targets.count == 1 && ports.count <= 40) ? .all : .openOnly

        let routing = interfaceManager.effectiveConfig()
        let tunIPs = Set(interfaceManager.activeTUNInterfaces.compactMap(\.ipv4))
        let timeout = timeoutSec
        let conc = concurrency
        let hosts = expanded.targets

        scanTask = Task {
            await PortScannerEngine.scan(
                hosts: hosts,
                ports: ports,
                timeout: timeout,
                concurrency: conc,
                routing: routing,
                tunIPCheck: { ip in
                    guard let ip = ip else { return false }
                    return IPUtils.isFakeIP(ip) || tunIPs.contains(ip)
                },
                onResult: { res in
                    Task { @MainActor in
                        self.results.append(res)
                        self.completedJobs += 1
                    }
                }
            )
            await MainActor.run {
                self.isScanning = false
            }
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    func exportCSV() {
        var lines = ["Host,ResolvedIP,Port,Service,Status,RTT_ms,LocalIP,UsedTUN,Detail"]
        for r in filteredResults {
            let rtt = r.rttMs.map { String(format: "%.2f", $0) } ?? ""
            lines.append("\(r.host),\(r.resolvedIP ?? ""),\(r.port),\(r.serviceName),\(r.status.rawValue),\(rtt),\(r.localIP ?? ""),\(r.usedTUN),\"\(r.detail)\"")
        }
        ExportHelper.saveTextFile(content: lines.joined(separator: "\n"), defaultFilename: "netpulse_portscan.csv", fileExtension: "csv")
    }
}

struct PortScannerView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var vm: PortScannerVM

    var body: some View {
        VStack(spacing: 12) {
            SectionCard(title: "批量端口与网段扫描", icon: "square.grid.3x3.topleft.filled") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("目标主机 / IP / CIDR 网段（如 192.168.1.0/24）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("IP / 域名 / CIDR", text: $vm.targetInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                                .onSubmit { vm.startScan(interfaceManager: interfaceManager) }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("端口列表或范围（如 22,80,443,8000-8010）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("端口", text: $vm.portsInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                                .onSubmit { vm.startScan(interfaceManager: interfaceManager) }
                        }
                    }

                    HStack(spacing: 8) {
                        Text("端口预设:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Button("Top 30") { vm.portsInput = PortScannerEngine.presetCommonPorts }
                        Button("Web") { vm.portsInput = PortScannerEngine.presetWebPorts }
                        Button("运维") { vm.portsInput = PortScannerEngine.presetOpsPorts }
                        Button("数据库") { vm.portsInput = PortScannerEngine.presetDBPorts }

                        if let phys = interfaceManager.activeBypassInterface, let ip = phys.ipv4 {
                            let parts = ip.split(separator: ".")
                            if parts.count == 4 {
                                let subnet = "\(parts[0]).\(parts[1]).\(parts[2]).0/24"
                                Button("本机 /24") {
                                    vm.targetInput = subnet
                                    vm.portsInput = "22,80,443,445,3389,8080"
                                }
                                .help("填充本机网段 \(subnet)")
                            }
                        }

                        Spacer(minLength: 8)

                        Picker("超时", selection: $vm.timeoutSec) {
                            Text("0.5s").tag(0.5)
                            Text("1.0s").tag(1.0)
                            Text("1.5s").tag(1.5)
                            Text("3.0s").tag(3.0)
                        }
                        .frame(width: 92)
                        .fixedSize()

                        Picker("并发", selection: $vm.concurrency) {
                            Text("16").tag(16)
                            Text("48").tag(48)
                            Text("96").tag(96)
                        }
                        .frame(width: 88)
                        .fixedSize()

                        if vm.isScanning {
                            Button(role: .destructive) {
                                vm.stopScan()
                            } label: {
                                Label("停止扫描", systemImage: "stop.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .fixedSize()
                        } else {
                            Button {
                                vm.startScan(interfaceManager: interfaceManager)
                            } label: {
                                Label("开始扫描", systemImage: "magnifyingglass")
                            }
                            .buttonStyle(.borderedProminent)
                            .fixedSize()
                        }
                    }
                    .controlSize(.small)

                    if let err = vm.errorMsg {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if vm.isScanning || vm.totalJobs > 0 {
                        HStack(spacing: 12) {
                            ProgressView(value: Double(vm.completedJobs), total: Double(max(1, vm.totalJobs)))
                            Text("\(vm.completedJobs) / \(vm.totalJobs)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 90, alignment: .trailing)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                MetricTile(title: "开放端口 (通)", value: "\(vm.openCount)", accent: .green)
                MetricTile(title: "收到 RST (主机活/端口关)", value: "\(vm.refusedCount)", accent: .orange)
                MetricTile(title: "超时 / 防火墙丢弃", value: "\(vm.timeoutCount)", accent: .red)
                MetricTile(
                    title: "当前出口策略",
                    value: interfaceManager.effectiveConfig().modeLabel,
                    accent: interfaceManager.effectiveConfig().isBypassingTUN ? .green : .orange
                )
            }

            SectionCard(
                title: "扫描结果 (\(vm.filteredResults.count))",
                icon: "tablecells",
                trailing: AnyView(
                    HStack(spacing: 8) {
                        Picker("", selection: $vm.filterMode) {
                            ForEach(PortScannerVM.FilterMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 340)
                        .controlSize(.small)

                        Button("导出 CSV") {
                            vm.exportCSV()
                        }
                        .controlSize(.small)
                        .disabled(vm.results.isEmpty)
                    }
                )
            ) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("目标主机").frame(width: 145, alignment: .leading)
                        Text("端口").frame(width: 60, alignment: .trailing)
                        Text("服务").frame(width: 82, alignment: .leading)
                        Text("状态").frame(width: 86, alignment: .leading)
                        Text("延迟").frame(width: 78, alignment: .trailing)
                        Text("本机源 IP").frame(width: 120, alignment: .leading)
                        Text("路径").frame(width: 68, alignment: .leading)
                        Text("说明").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

                    if vm.filteredResults.isEmpty {
                        Text(vm.isScanning ? "正在并发探测中..." : "暂无符合过滤条件的结果（可切换上方筛选条件查看全部结果）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(vm.filteredResults) { r in
                                    HStack(spacing: 8) {
                                        Text(r.host).frame(width: 145, alignment: .leading)
                                        Text("\(r.port)").fontWeight(.semibold).frame(width: 60, alignment: .trailing)
                                        Text(r.serviceName).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                                        Text(r.status.rawValue).fontWeight(.semibold).foregroundStyle(r.status.color).frame(width: 86, alignment: .leading)
                                        Text(r.rttMs.map { String(format: "%.1f ms", $0) } ?? "-").frame(width: 78, alignment: .trailing)
                                        Text(r.localIP ?? "-").foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
                                        Text(r.usedTUN ? "TUN" : "直连").foregroundStyle(r.usedTUN ? Color.orange : Color.green).frame(width: 68, alignment: .leading)
                                        Text(r.detail).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(r.status == .open ? Color.green.opacity(0.06) : Color.clear)
                                    .textSelection(.enabled)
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
}
