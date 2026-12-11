import Foundation
import SwiftUI
import Combine

@MainActor
final class MonitorTarget: ObservableObject, Identifiable {
    let id = UUID()
    let host: String
    let port: Int
    let proto: ProbeProtocol
    @Published var intervalSeconds: Double
    @Published var timeoutSeconds: Double
    @Published var isRunning: Bool = false

    @Published var samples: [ProbeSample] = []
    @Published var totalSent: Int = 0
    @Published var totalSuccess: Int = 0
    @Published var totalFailed: Int = 0
    @Published var minMs: Double? = nil
    @Published var maxMs: Double? = nil
    @Published var sumMs: Double = 0
    @Published var rttCount: Int = 0
    @Published var consecutiveFailures: Int = 0
    @Published var maxConsecutiveFailures: Int = 0

    @Published var lastResolvedIP: String? = nil
    @Published var lastLocalIP: String? = nil
    @Published var lastLocalInterface: String? = nil
    @Published var lastUsedTUN: Bool = false
    @Published var lastIsFakeIP: Bool = false
    @Published var startedAt: Date? = nil

    private var loopTask: Task<Void, Never>? = nil
    private let maxSamplesStored = 600

    init(
        host: String,
        port: Int,
        proto: ProbeProtocol,
        intervalSeconds: Double = 1.0,
        timeoutSeconds: Double = 2.0
    ) {
        self.host = host
        self.port = port
        self.proto = proto
        self.intervalSeconds = intervalSeconds
        self.timeoutSeconds = timeoutSeconds
    }

    var displayTarget: String {
        proto == .tcp ? "\(host):\(port)" : host
    }

    var latestSample: ProbeSample? {
        samples.last
    }

    var avgMs: Double? {
        rttCount > 0 ? (sumMs / Double(rttCount)) : nil
    }

    var lossPercent: Double {
        guard totalSent > 0 else { return 0 }
        return Double(totalFailed) / Double(totalSent) * 100.0
    }

    var availabilityPercent: Double {
        guard totalSent > 0 else { return 0 }
        return Double(totalSuccess) / Double(totalSent) * 100.0
    }

    func start(interfaceManager: InterfaceManager) {
        guard !isRunning else { return }
        isRunning = true
        if startedAt == nil { startedAt = Date() }

        loopTask = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled && self.isRunning {
                let iterStart = DispatchTime.now().uptimeNanoseconds
                let routing = interfaceManager.effectiveConfig()
                let seq = self.totalSent + 1

                let sample: ProbeSample
                if self.proto == .tcp {
                    let outcome = await TCPProbeEngine.probe(
                        host: self.host,
                        port: self.port,
                        timeout: self.timeoutSeconds,
                        routing: routing
                    )
                    let localIf = routing.boundInterface ?? interfaceManager.interfaceName(forLocalIP: outcome.localIP)
                    let usedTun = outcome.isFakeIP || interfaceManager.isLocalIPOnTUN(outcome.localIP)
                    sample = ProbeSample(
                        seq: seq,
                        timestamp: Date(),
                        status: outcome.status,
                        rttMs: outcome.rttMs,
                        resolvedIP: outcome.resolvedIP,
                        localIP: outcome.localIP,
                        localInterface: localIf,
                        usedTUN: usedTun,
                        isFakeIP: outcome.isFakeIP,
                        detail: outcome.detail
                    )
                } else {
                    let outcome = await ICMPPingEngine.probeOnce(
                        host: self.host,
                        timeout: self.timeoutSeconds,
                        routing: routing
                    )
                    let localIf = routing.boundInterface
                    let localIP = localIf.flatMap { name in interfaceManager.interfaces.first(where: { $0.name == name })?.ipv4 }
                    let usedTun = outcome.isFakeIP || (routing.boundInterface == nil && interfaceManager.hasTUNRouteHijack)
                    sample = ProbeSample(
                        seq: seq,
                        timestamp: Date(),
                        status: outcome.status,
                        rttMs: outcome.rttMs,
                        resolvedIP: outcome.resolvedIP,
                        localIP: localIP,
                        localInterface: localIf,
                        usedTUN: usedTun,
                        isFakeIP: outcome.isFakeIP,
                        detail: outcome.detail
                    )
                }

                if Task.isCancelled || !self.isRunning { break }
                self.record(sample)

                let elapsedNs = DispatchTime.now().uptimeNanoseconds - iterStart
                let intervalNs = UInt64(max(0.2, self.intervalSeconds) * 1_000_000_000)
                if intervalNs > elapsedNs {
                    let sleepNs = intervalNs - elapsedNs
                    try? await Task.sleep(nanoseconds: sleepNs)
                }
            }
            self.isRunning = false
        }
    }

    func stop() {
        isRunning = false
        loopTask?.cancel()
        loopTask = nil
    }

    func clearHistory() {
        samples.removeAll()
        totalSent = 0
        totalSuccess = 0
        totalFailed = 0
        minMs = nil
        maxMs = nil
        sumMs = 0
        rttCount = 0
        consecutiveFailures = 0
        maxConsecutiveFailures = 0
        startedAt = isRunning ? Date() : nil
    }

    private func record(_ sample: ProbeSample) {
        totalSent += 1
        if sample.status.isReachable {
            totalSuccess += 1
            consecutiveFailures = 0
        } else {
            totalFailed += 1
            consecutiveFailures += 1
            if consecutiveFailures > maxConsecutiveFailures {
                maxConsecutiveFailures = consecutiveFailures
            }
        }

        if let rtt = sample.rttMs, sample.status.isReachable {
            sumMs += rtt
            rttCount += 1
            if let curMin = minMs { minMs = min(curMin, rtt) } else { minMs = rtt }
            if let curMax = maxMs { maxMs = max(curMax, rtt) } else { maxMs = rtt }
        }

        if let ip = sample.resolvedIP { lastResolvedIP = ip }
        if let lip = sample.localIP { lastLocalIP = lip }
        if let lif = sample.localInterface { lastLocalInterface = lif }
        lastUsedTUN = sample.usedTUN
        lastIsFakeIP = sample.isFakeIP

        samples.append(sample)
        if samples.count > maxSamplesStored {
            samples.removeFirst(samples.count - maxSamplesStored)
        }
    }

    func exportCSV() -> String {
        var lines = ["Seq,Timestamp,Target,Protocol,Status,RTT_ms,ResolvedIP,LocalIP,Interface,UsedTUN,FakeIP,Detail"]
        for s in samples {
            let rttStr = s.rttMs.map { String(format: "%.2f", $0) } ?? ""
            let escapedDetail = s.detail.replacingOccurrences(of: "\"", with: "\"\"")
            lines.append("\(s.seq),\(s.formattedFullTime),\(displayTarget),\(proto.rawValue),\(s.status.rawValue),\(rttStr),\(s.resolvedIP ?? ""),\(s.localIP ?? ""),\(s.localInterface ?? ""),\(s.usedTUN),\(s.isFakeIP),\"\(escapedDetail)\"")
        }
        return lines.joined(separator: "\n")
    }

    func exportMarkdown() -> String {
        let minS = minMs.map { String(format: "%.2f ms", $0) } ?? "-"
        let avgS = avgMs.map { String(format: "%.2f ms", $0) } ?? "-"
        let maxS = maxMs.map { String(format: "%.2f ms", $0) } ?? "-"
        var md = """
        ### NetPulse 持续探测报告 — \(displayTarget) (\(proto.rawValue))
        - **解析 IP**: \(lastResolvedIP ?? "-")
        - **出口路径**: \(lastUsedTUN ? "经过 VPN/TUN" : "物理直连") (\(lastLocalInterface ?? "-") \(lastLocalIP ?? ""))
        - **探测统计**: 共 \(totalSent) 次 | 成功 \(totalSuccess) | 失败 \(totalFailed) | 丢包率 \(String(format: "%.2f%%", lossPercent))
        - **延迟统计 (Min / Avg / Max)**: \(minS) / \(avgS) / \(maxS)
        - **最大连续失败**: \(maxConsecutiveFailures) 次

        | 序号 | 时间 | 状态 | 延迟(ms) | 解析IP | 源IP | 路径 | 说明 |
        | ---: | :--- | :--- | ---: | :--- | :--- | :--- | :--- |
        """
        for s in samples.suffix(100) {
            let rtt = s.rttMs.map { String(format: "%.2f", $0) } ?? "-"
            let path = s.usedTUN ? "TUN" : (s.localInterface ?? "直连")
            md += "\n| \(s.seq) | \(s.formattedTime) | \(s.status.rawValue) | \(rtt) | \(s.resolvedIP ?? "-") | \(s.localIP ?? "-") | \(path) | \(s.detail) |"
        }
        return md
    }
}

@MainActor
final class MonitorStore: ObservableObject {
    @Published var targets: [MonitorTarget] = []
    @Published var selectedTargetID: UUID? = nil

    var selectedTarget: MonitorTarget? {
        targets.first(where: { $0.id == selectedTargetID }) ?? targets.first
    }

    func addTarget(
        rawInput: String,
        portOverride: Int?,
        proto: ProbeProtocol,
        interval: Double,
        timeout: Double,
        autoStart: Bool = true,
        interfaceManager: InterfaceManager
    ) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let parsed = IPUtils.parseHostAndPort(trimmed, fallbackPort: portOverride ?? 443)
        let finalPort = (trimmed.contains(":") || trimmed.contains(" ") || trimmed.lowercased().hasPrefix("http")) ? parsed.port : (portOverride ?? parsed.port)

        let target = MonitorTarget(
            host: parsed.host,
            port: finalPort,
            proto: proto,
            intervalSeconds: interval,
            timeoutSeconds: timeout
        )
        targets.append(target)
        selectedTargetID = target.id
        if autoStart {
            target.start(interfaceManager: interfaceManager)
        }
    }

    func removeTarget(_ target: MonitorTarget) {
        target.stop()
        targets.removeAll(where: { $0.id == target.id })
        if selectedTargetID == target.id {
            selectedTargetID = targets.first?.id
        }
    }

    func startAll(interfaceManager: InterfaceManager) {
        for t in targets where !t.isRunning {
            t.start(interfaceManager: interfaceManager)
        }
    }

    func stopAll() {
        for t in targets {
            t.stop()
        }
    }
}
