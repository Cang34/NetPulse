import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRegistry.shared.terminateAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct NetPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var interfaceManager = InterfaceManager()
    @StateObject private var monitorStore = MonitorStore()

    var body: some Scene {
        WindowGroup("NetPulse") {
            ContentView()
                .environmentObject(interfaceManager)
                .environmentObject(monitorStore)
        }
        .defaultSize(width: 1220, height: 780)
        .commands {
            CommandMenu("网络控制") {
                Button("切换 绕过 VPN TUN 开关") {
                    interfaceManager.bypassTUN.toggle()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("刷新本机网卡与路由") {
                    Task { await interfaceManager.refresh() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("全部开始持续监控") {
                    monitorStore.startAll(interfaceManager: interfaceManager)
                }
                Button("全部停止持续监控") {
                    monitorStore.stopAll()
                }
            }
        }
    }
}
