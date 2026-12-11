import SwiftUI

@MainActor
final class ContentViewState: ObservableObject {
    @Published var selection: SidebarSection? = .monitor
    @Published var showDNSPopover: Bool = false
}

struct ContentView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @EnvironmentObject var monitorStore: MonitorStore

    @StateObject private var ui: ContentViewState
    @StateObject private var portScanVM = PortScannerVM()
    @StateObject private var tracerouteVM = TracerouteVM()
    @StateObject private var dnsCompareVM = DNSCompareVM()
    @StateObject private var httpTLSVM: HTTPTLSVM
    @StateObject private var localNetVM = LocalNetworkVM()
    @StateObject private var subnetVM = SubnetCalcVM()

    @MainActor
    init(ui: ContentViewState? = nil, httpTLSVM: HTTPTLSVM? = nil) {
        _ui = StateObject(wrappedValue: ui ?? ContentViewState())
        _httpTLSVM = StateObject(wrappedValue: httpTLSVM ?? HTTPTLSVM())
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 265)
        } detail: {
            detailContent
                .frame(minWidth: 840, minHeight: 580)
                .toolbar {
                    ToolbarItemGroup(placement: .automatic) {
                        toolbarBypassSwitch
                    }
                }
        }
        .navigationTitle(ui.selection?.rawValue ?? "NetPulse")
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.06, green: 0.45, blue: 0.88), Color(red: 0.04, green: 0.72, blue: 0.76)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 30, height: 30)
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("NetPulse")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                    Text("macOS 网络综合诊断")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            List(SidebarSection.allCases, selection: $ui.selection) { item in
                NavigationLink(value: item) {
                    sidebarRow(item)
                }
            }
            .listStyle(.sidebar)

            Divider()

            vpnBypassCard
                .padding(10)
        }
    }

    private func sidebarRow(_ item: SidebarSection) -> some View {
        HStack(spacing: 9) {
            Image(systemName: item.icon)
                .frame(width: 18)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.rawValue)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if item == .monitor {
                        let runningCount = monitorStore.targets.filter(\.isRunning).count
                        if runningCount > 0 {
                            Text("\(runningCount)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.22), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                }
                Text(item.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - Clean VPN TUN Bypass Switch Card

    private var vpnBypassCard: some View {
        let cfg = interfaceManager.effectiveConfig()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: interfaceManager.bypassTUN ? "bolt.shield.fill" : "shield.lefthalf.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(interfaceManager.bypassTUN ? Color.green : Color.secondary)
                Text("绕过 VPN TUN")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Toggle("", isOn: $interfaceManager.bypassTUN)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            if interfaceManager.bypassTUN {
                if let phys = interfaceManager.activeBypassInterface {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                        Text("直连 \(phys.shortLabel)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Button {
                            Task { await interfaceManager.refresh() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.borderless)
                        .help("刷新本机网卡与路由")
                    }

                    if interfaceManager.physicalInterfaces.count > 1 {
                        Picker("物理网卡", selection: $interfaceManager.selectedPhysicalInterface) {
                            ForEach(interfaceManager.physicalInterfaces) { nic in
                                Text(nic.shortLabel).tag(nic.name)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    HStack(spacing: 4) {
                        Text("DNS: \(cfg.bypassDNSServers.first ?? "自动")")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("设置") {
                            ui.showDNSPopover.toggle()
                        }
                        .font(.system(size: 10))
                        .buttonStyle(.link)
                        .popover(isPresented: $ui.showDNSPopover, arrowEdge: .trailing) {
                            BypassDNSPopoverView(cfg: cfg)
                                .environmentObject(interfaceManager)
                        }
                    }
                } else {
                    Text("未检测到活跃物理网卡")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                }
            } else {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                    Text("不绕过（跟随系统 / VPN）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        Task { await interfaceManager.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.borderless)
                    .help("刷新本机网卡与路由")
                }
            }

            if interfaceManager.hasTUNRouteHijack || !interfaceManager.activeTUNInterfaces.isEmpty {
                Divider()
                Text(tunStatusLine)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help("当前检测到活跃 VPN TUN：\(interfaceManager.tunHijackSummary)")
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(interfaceManager.bypassTUN ? Color.green.opacity(0.32) : Color.primary.opacity(0.10), lineWidth: 0.8)
        )
    }

    private var tunStatusLine: String {
        if !interfaceManager.tunHijackSummary.isEmpty {
            return "已检测 TUN: \(interfaceManager.tunHijackSummary)"
        }
        if let first = interfaceManager.activeTUNInterfaces.first {
            return "已检测 TUN: \(first.shortLabel)"
        }
        return "VPN TUN 运行中"
    }

    // MARK: - Toolbar Switch

    private var toolbarBypassSwitch: some View {
        HStack(spacing: 8) {
            if interfaceManager.bypassTUN, let phys = interfaceManager.activeBypassInterface {
                StatusBadge(text: "直连 \(phys.name)", color: .green, icon: "bolt.shield.fill")
            } else {
                StatusBadge(text: "跟随系统", color: .orange, icon: "shield.lefthalf.filled")
            }

            Toggle("绕过 TUN", isOn: $interfaceManager.bypassTUN)
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("开启：强制经物理网卡直连并绕过 VPN TUN；关闭：跟随系统路由（快捷键 ⌘⇧B）")
        }
        .fixedSize()
    }

    // MARK: - Detail Views

    @ViewBuilder
    private var detailContent: some View {
        switch ui.selection ?? .monitor {
        case .monitor:
            MonitorView()
        case .portScan:
            PortScannerView(vm: portScanVM)
        case .traceroute:
            TracerouteView(vm: tracerouteVM)
        case .dnsCompare:
            DNSCompareView(vm: dnsCompareVM)
        case .httpTLS:
            HTTPTLSView(vm: httpTLSVM)
        case .localNet:
            LocalNetworkView(vm: localNetVM)
        case .subnetCalc:
            SubnetCalcView(vm: subnetVM)
        }
    }
}

private struct BypassDNSPopoverView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    let cfg: EffectiveRoutingConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("绕过 TUN 专用 DNS")
                .font(.headline)
            Text("开启「绕过 VPN TUN」探测域名时，会直接通过物理网卡 (IP_BOUND_IF) 向此 DNS 发包，避免拿到 TUN 的 Fake-IP (198.18.0.0/15)。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("留空=自动 DHCP + 223.5.5.5（可填内网DNS）", text: $interfaceManager.customBypassDNS)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            HStack(spacing: 6) {
                Button("自动 DHCP") { interfaceManager.customBypassDNS = "" }
                Button("223.5.5.5") { interfaceManager.customBypassDNS = "223.5.5.5" }
                Button("119.29.29.29") { interfaceManager.customBypassDNS = "119.29.29.29" }
                Button("8.8.8.8") { interfaceManager.customBypassDNS = "8.8.8.8" }
            }
            .controlSize(.small)
            Text("当前生效队列：\(cfg.bypassDNSServers.joined(separator: " → "))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 350)
    }
}
