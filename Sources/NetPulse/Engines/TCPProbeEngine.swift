import Foundation
import Darwin

struct TCPProbeOutcome: Sendable {
    let status: ProbeStatus
    let rttMs: Double?
    let resolvedIP: String?
    let localIP: String?
    let localPort: UInt16?
    let isFakeIP: Bool
    let detail: String
}

/// Pure-Swift BSD socket TCP port probe with macOS kernel-level IP_BOUND_IF / IPV6_BOUND_IF support
/// to truly bypass VPN TUN (utun*) routes.
enum TCPProbeEngine {
    static func probe(
        host: String,
        port: Int,
        timeout: TimeInterval,
        routing: EffectiveRoutingConfig,
        preResolvedIP: String? = nil
    ) async -> TCPProbeOutcome {
        guard (1...65535).contains(port) else {
            return TCPProbeOutcome(status: .error, rttMs: nil, resolvedIP: nil, localIP: nil, localPort: nil, isFakeIP: false, detail: "端口范围无效 (1-65535)")
        }

        let targetIP: String
        let isFakeIP: Bool

        if let pre = preResolvedIP, IPUtils.isIPAddress(pre) {
            targetIP = pre
            isFakeIP = IPUtils.isFakeIP(pre)
        } else {
            let dnsRes = await BoundDNSResolver.resolveHost(host, routing: routing, timeout: min(timeout, 2.5))
            guard let ip = dnsRes.ip else {
                return TCPProbeOutcome(
                    status: .dnsError,
                    rttMs: nil,
                    resolvedIP: nil,
                    localIP: nil,
                    localPort: nil,
                    isFakeIP: false,
                    detail: dnsRes.error ?? "DNS 解析失败"
                )
            }
            targetIP = ip
            isFakeIP = dnsRes.isFakeIP
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = syncTCPConnect(
                    ip: targetIP,
                    port: UInt16(port),
                    timeout: timeout,
                    boundInterface: routing.boundInterface,
                    isFakeIP: isFakeIP
                )
                continuation.resume(returning: outcome)
            }
        }
    }

    private static func syncTCPConnect(
        ip: String,
        port: UInt16,
        timeout: TimeInterval,
        boundInterface: String?,
        isFakeIP: Bool
    ) -> TCPProbeOutcome {
        let isV6 = IPUtils.isIPv6(ip)
        let family = isV6 ? AF_INET6 : AF_INET

        let fd = Darwin.socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else {
            return TCPProbeOutcome(
                status: .error, rttMs: nil, resolvedIP: ip, localIP: nil, localPort: nil,
                isFakeIP: isFakeIP, detail: "创建套接字失败: \(String(cString: strerror(errno)))"
            )
        }
        defer { Darwin.close(fd) }

        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))

        // Bind to physical interface using macOS kernel scoped routing (IP_BOUND_IF / IPV6_BOUND_IF)
        if let iface = boundInterface, !iface.isEmpty {
            var ifIdx = if_nametoindex(iface)
            guard ifIdx != 0 else {
                return TCPProbeOutcome(
                    status: .error, rttMs: nil, resolvedIP: ip, localIP: nil, localPort: nil,
                    isFakeIP: isFakeIP, detail: "网卡 \(iface) 不存在"
                )
            }
            let rc: Int32
            if isV6 {
                rc = setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &ifIdx, socklen_t(MemoryLayout<UInt32>.size))
            } else {
                rc = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIdx, socklen_t(MemoryLayout<UInt32>.size))
            }
            if rc != 0 {
                return TCPProbeOutcome(
                    status: .error, rttMs: nil, resolvedIP: ip, localIP: nil, localPort: nil,
                    isFakeIP: isFakeIP, detail: "绑定网卡 \(iface) 失败: \(String(cString: strerror(errno)))"
                )
            }
        }

        // Set non-blocking
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let startNs = DispatchTime.now().uptimeNanoseconds
        let connectResult: Int32

        if isV6 {
            var addr6 = sockaddr_in6()
            addr6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr6.sin6_family = sa_family_t(AF_INET6)
            addr6.sin6_port = port.bigEndian
            guard ip.withCString({ inet_pton(AF_INET6, $0, &addr6.sin6_addr) }) == 1 else {
                return TCPProbeOutcome(status: .error, rttMs: nil, resolvedIP: ip, localIP: nil, localPort: nil, isFakeIP: isFakeIP, detail: "无效 IPv6 地址")
            }
            connectResult = withUnsafePointer(to: &addr6) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var addr4 = sockaddr_in()
            addr4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr4.sin_family = sa_family_t(AF_INET)
            addr4.sin_port = port.bigEndian
            guard ip.withCString({ inet_pton(AF_INET, $0, &addr4.sin_addr) }) == 1 else {
                return TCPProbeOutcome(status: .error, rttMs: nil, resolvedIP: ip, localIP: nil, localPort: nil, isFakeIP: isFakeIP, detail: "无效 IPv4 地址")
            }
            connectResult = withUnsafePointer(to: &addr4) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        if connectResult == 0 {
            let rtt = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
            let local = readLocalAddress(fd: fd, isV6: isV6)
            return TCPProbeOutcome(
                status: .open, rttMs: rtt, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "TCP 三次握手成功"
            )
        }

        let err = errno
        if err != EINPROGRESS {
            let rtt = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
            let local = readLocalAddress(fd: fd, isV6: isV6)
            return classifyConnectError(err, rttMs: rtt, ip: ip, local: local, isFakeIP: isFakeIP)
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let timeoutMs = Int32(max(100, timeout * 1000))
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        let rtt = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        let local = readLocalAddress(fd: fd, isV6: isV6)

        if pollRes == 0 {
            return TCPProbeOutcome(
                status: .timeout, rttMs: nil, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "连接超时 (>\(String(format: "%.1f", timeout))s，可能被防火墙丢弃或链路不通)"
            )
        }
        if pollRes < 0 {
            return TCPProbeOutcome(
                status: .error, rttMs: nil, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "poll 失败: \(String(cString: strerror(errno)))"
            )
        }

        var soError: Int32 = 0
        var soErrorLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &soErrorLen) == 0 else {
            return TCPProbeOutcome(
                status: .error, rttMs: nil, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "获取连接状态失败"
            )
        }

        if soError == 0 {
            return TCPProbeOutcome(
                status: .open, rttMs: rtt, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "TCP 三次握手成功"
            )
        } else {
            return classifyConnectError(soError, rttMs: rtt, ip: ip, local: local, isFakeIP: isFakeIP)
        }
    }

    private static func classifyConnectError(
        _ err: Int32,
        rttMs: Double,
        ip: String,
        local: (ip: String?, port: UInt16?),
        isFakeIP: Bool
    ) -> TCPProbeOutcome {
        switch err {
        case ECONNREFUSED:
            return TCPProbeOutcome(
                status: .refused, rttMs: rttMs, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "主机可达，但端口关闭 (收到 TCP RST)"
            )
        case ETIMEDOUT:
            return TCPProbeOutcome(
                status: .timeout, rttMs: nil, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "连接超时 (ETIMEDOUT)"
            )
        case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN:
            return TCPProbeOutcome(
                status: .unreachable, rttMs: nil, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: "路由/主机不可达 (\(String(cString: strerror(err))))"
            )
        default:
            return TCPProbeOutcome(
                status: .error, rttMs: nil, resolvedIP: ip,
                localIP: local.ip, localPort: local.port,
                isFakeIP: isFakeIP, detail: String(cString: strerror(err))
            )
        }
    }

    private static func readLocalAddress(fd: Int32, isV6: Bool) -> (ip: String?, port: UInt16?) {
        if isV6 {
            var local = sockaddr_in6()
            var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let ok = withUnsafeMutablePointer(to: &local) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getsockname(fd, sa, &len) == 0
                }
            }
            guard ok else { return (nil, nil) }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            var addrCopy = local.sin6_addr
            if inet_ntop(AF_INET6, &addrCopy, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return (String(cString: buf), UInt16(bigEndian: local.sin6_port))
            }
            return (nil, nil)
        } else {
            var local = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &local) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getsockname(fd, sa, &len) == 0
                }
            }
            guard ok else { return (nil, nil) }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var addrCopy = local.sin_addr
            if inet_ntop(AF_INET, &addrCopy, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                return (String(cString: buf), UInt16(bigEndian: local.sin_port))
            }
            return (nil, nil)
        }
    }
}
