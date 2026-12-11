import SwiftUI

@MainActor
final class LocalNetworkVM: ObservableObject {
    enum LocalTab: String, CaseIterable, Identifiable {
        case interfaces = "本机网卡与出口"
        case routes = "路由表 (IPv4)"
        case ports = "本机监听端口"
        case dnsProxy = "DNS 与代理"
        case arp = "ARP 邻居表"
        var id: String { rawValue }
    }

    @Published var activeTab: LocalTab = .interfaces
    @Published var searchText: String = ""

    @Published var routes: [RouteEntry] = []
    @Published var listeningPorts: [ListeningPortEntry] = []
    @Published var dnsRaw: String = ""
    @Published var proxyRaw: String = ""
    @Published var arpEntries: [ARPEntry] = []

    @Published var egressIP: EgressIPInfo? = nil
    @Published var isTestingPublicIP: Bool = false
    @Published var isLoading: Bool = false
    private var hasLoadedOnce: Bool = false

    func loadIfNeeded(interfaceManager: InterfaceManager) async {
        guard !hasLoadedOnce else { return }
        hasLoadedOnce = true
        await reloadAll(interfaceManager: interfaceManager)
    }

    func reloadAll(interfaceManager: InterfaceManager) async {
        isLoading = true
        await interfaceManager.refresh()
        async let r = LocalNetworkEngine.fetchRoutes()
        async let p = LocalNetworkEngine.fetchListeningPorts()
        async let dp = LocalNetworkEngine.fetchDNSAndProxyRaw()
        async let a = LocalNetworkEngine.fetchARP()

        routes = await r
        listeningPorts = await p
        let dpRes = await dp
        dnsRaw = dpRes.dns
        proxyRaw = dpRes.proxy
        arpEntries = await a
        isLoading = false
    }

    func runEgressIPCheck(interfaceManager: InterfaceManager) {
        isTestingPublicIP = true
        let cfg = interfaceManager.effectiveConfig()
        Task {
            let info = await LocalNetworkEngine.fetchCurrentEgressIP(routing: cfg)
            await MainActor.run {
                self.egressIP = info
                self.isTestingPublicIP = false
            }
        }
    }
}

struct LocalNetworkView: View {
    @EnvironmentObject var interfaceManager: InterfaceManager
    @ObservedObject var vm: LocalNetworkVM

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Picker("", selection: $vm.activeTab) {
                    ForEach(LocalNetworkVM.LocalTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                if vm.activeTab == .routes || vm.activeTab == .ports || vm.activeTab == .arp {
                    TextField("搜索过滤...", text: $vm.searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                }

                Button {
                    Task { await vm.reloadAll(interfaceManager: interfaceManager) }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .fixedSize()
                .disabled(vm.isLoading)
            }

            switch vm.activeTab {
            case .interfaces:
                interfacesTab
            case .routes:
                routesTab
            case .ports:
                listeningPortsTab
            case .dnsProxy:
                dnsProxyTab
            case .arp:
                arpTab
            }
        }
        .padding(14)
        .task {
            await vm.loadIfNeeded(interfaceManager: interfaceManager)
        }
    }

    private var interfacesTab: some View {
        let cfg = interfaceManager.effectiveConfig()
        return ScrollView {
            VStack(spacing: 12) {
                SectionCard(
                    title: "当前出口公网 IP 检测",
                    icon: "globe",
                    trailing: AnyView(
                        HStack(spacing: 8) {
                            StatusBadge(
                                text: cfg.isBypassingTUN ? "已绕过 TUN (\(cfg.boundInterface ?? "-"))" : "不绕过 TUN (跟随系统)",
                                color: cfg.isBypassingTUN ? .green : .orange,
                                icon: cfg.isBypassingTUN ? "bolt.shield.fill" : "shield.lefthalf.filled"
                            )
                            Button {
                                vm.runEgressIPCheck(interfaceManager: interfaceManager)
                            } label: {
                                Label(vm.isTestingPublicIP ? "检测中..." : "检测公网 IP", systemImage: "magnifyingglass")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isTestingPublicIP)
                        }
                    )
                ) {
                    if let info = vm.egressIP {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(info.publicIPText ?? info.error ?? "-")
                                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(info.publicIPText != nil ? Color.primary : Color.red)
                                    .textSelection(.enabled)

                                HStack(spacing: 12) {
                                    if let lip = info.localIP, !lip.isEmpty {
                                        Text("本机源 IP: \(lip)")
                                    }
                                    if let iface = info.boundInterface {
                                        Text("绑定网卡: \(iface)")
                                    }
                                    if let ms = info.latencyMs {
                                        Text(String(format: "耗时: %.0f ms", ms))
                                    }
                                }
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background((info.bypassedTUN ? Color.green : Color.orange).opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text("按当前「绕过 VPN TUN」开关状态检测本机公网出口 IP 与归属地。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                SectionCard(title: "本机网络接口 (\(interfaceManager.interfaces.count))", icon: "network") {
                    VStack(spacing: 8) {
                        ForEach(interfaceManager.interfaces) { iface in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(iface.name)
                                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        Text(iface.displayName)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        StatusBadge(text: iface.kind.rawValue, color: kindColor(iface.kind))
                                        if iface.isDefaultGateway {
                                            StatusBadge(text: "默认物理出口", color: .green, icon: "star.fill")
                                        }
                                    }
                                    HStack(spacing: 14) {
                                        if let v4 = iface.ipv4 {
                                            Text("IPv4: \(v4)\(iface.netmask.map { " / \($0)" } ?? "")")
                                        }
                                        if let gw = iface.gateway {
                                            Text("网关: \(gw)")
                                        }
                                        if !iface.dhcpDNS.isEmpty {
                                            Text("DHCP DNS: \(iface.dhcpDNS.joined(separator: ", "))")
                                        }
                                        if let mac = iface.macAddress {
                                            Text("MAC: \(mac)")
                                        }
                                    }
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .textSelection(.enabled)

                                    if let v6 = iface.ipv6 {
                                        Text("IPv6: \(v6)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .textSelection(.enabled)
                                    }
                                }
                                Spacer()
                                Circle()
                                    .fill(iface.isUp && iface.isRunning ? Color.green : Color.secondary.opacity(0.4))
                                    .frame(width: 8, height: 8)
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private var routesTab: some View {
        let q = vm.searchText
        let filtered = vm.routes.filter { r in
            q.isEmpty ||
            r.destination.localizedCaseInsensitiveContains(q) ||
            r.gateway.localizedCaseInsensitiveContains(q) ||
            r.netif.localizedCaseInsensitiveContains(q)
        }
        return SectionCard(title: "IPv4 路由表 (\(filtered.count) 条，TUN 路由 \(vm.routes.filter(\.isTUN).count) 条)", icon: "arrow.triangle.turn.up.right.diamond") {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("目的网段").frame(width: 170, alignment: .leading)
                    Text("下一跳网关").frame(width: 170, alignment: .leading)
                    Text("标志 (Flags)").frame(width: 100, alignment: .leading)
                    Text("出口网卡").frame(width: 110, alignment: .leading)
                    Text("标记").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { r in
                            let ifaceColor: Color = r.isTUN ? .orange : (r.isDefault ? .green : .primary)
                            HStack(spacing: 8) {
                                Text(r.destination)
                                    .fontWeight(r.isDefault ? .bold : .regular)
                                    .frame(width: 170, alignment: .leading)
                                Text(r.gateway)
                                    .frame(width: 170, alignment: .leading)
                                Text(r.flags)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 100, alignment: .leading)
                                Text(r.netif)
                                    .fontWeight(r.isTUN || r.isDefault ? .semibold : .regular)
                                    .foregroundStyle(ifaceColor)
                                    .frame(width: 110, alignment: .leading)
                                Text(r.isTUN ? "VPN/TUN 接管路由" : (r.isDefault ? "默认网关" : ""))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(r.isTUN ? Color.orange : Color.green)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(r.isTUN ? Color.orange.opacity(0.05) : (r.isDefault ? Color.green.opacity(0.05) : Color.clear))
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var listeningPortsTab: some View {
        let q = vm.searchText
        let filtered = vm.listeningPorts.filter { p in
            q.isEmpty ||
            p.processName.localizedCaseInsensitiveContains(q) ||
            p.port.localizedCaseInsensitiveContains(q) ||
            p.address.localizedCaseInsensitiveContains(q) ||
            p.pid.localizedCaseInsensitiveContains(q)
        }
        return SectionCard(title: "本机监听端口与占用进程 (\(filtered.count))", icon: "ear.and.waveform") {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("协议").frame(width: 54, alignment: .leading)
                    Text("端口").frame(width: 72, alignment: .trailing)
                    Text("绑定地址").frame(width: 180, alignment: .leading)
                    Text("进程名").frame(width: 180, alignment: .leading)
                    Text("PID").frame(width: 72, alignment: .trailing)
                    Text("用户").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { p in
                            HStack(spacing: 8) {
                                Text(p.proto)
                                    .foregroundStyle(p.proto == "TCP" ? Color.blue : Color.purple)
                                    .fontWeight(.semibold)
                                    .frame(width: 54, alignment: .leading)
                                Text(p.port)
                                    .fontWeight(.bold)
                                    .frame(width: 72, alignment: .trailing)
                                Text(p.address)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 180, alignment: .leading)
                                Text(p.processName)
                                    .frame(width: 180, alignment: .leading)
                                Text(p.pid)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 72, alignment: .trailing)
                                Text(p.user)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var dnsProxyTab: some View {
        HStack(spacing: 12) {
            SectionCard(title: "系统 DNS 配置 (scutil --dns)", icon: "server.rack") {
                ScrollView {
                    Text(vm.dnsRaw.isEmpty ? "加载中..." : vm.dnsRaw)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SectionCard(title: "系统代理配置 (scutil --proxy)", icon: "arrow.triangle.swap") {
                ScrollView {
                    Text(vm.proxyRaw.isEmpty ? "加载中..." : vm.proxyRaw)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var arpTab: some View {
        let q = vm.searchText
        let filtered = vm.arpEntries.filter { a in
            q.isEmpty ||
            a.ip.localizedCaseInsensitiveContains(q) ||
            a.mac.localizedCaseInsensitiveContains(q) ||
            a.interfaceName.localizedCaseInsensitiveContains(q)
        }
        return SectionCard(title: "ARP 局域网邻居表 (\(filtered.count))", icon: "point.3.connected.trianglepath.dotted") {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("IP 地址").frame(width: 160, alignment: .leading)
                    Text("MAC 地址").frame(width: 160, alignment: .leading)
                    Text("网卡").frame(width: 80, alignment: .leading)
                    Text("原始记录").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { a in
                            HStack(spacing: 8) {
                                Text(a.ip).frame(width: 160, alignment: .leading)
                                Text(a.mac).frame(width: 160, alignment: .leading)
                                Text(a.interfaceName).foregroundStyle(.blue).frame(width: 80, alignment: .leading)
                                Text(a.raw).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func kindColor(_ kind: InterfaceKind) -> Color {
        switch kind {
        case .physical: return .blue
        case .vpnTun: return .orange
        case .virtualBridge: return .purple
        case .loopback: return .secondary
        case .other: return .secondary
        }
    }
}
