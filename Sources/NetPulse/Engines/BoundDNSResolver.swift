import Foundation
import Darwin

enum BoundDNSResolver {
    struct ResolveOutcome: Sendable {
        let ip: String?
        let isFakeIP: Bool
        let dnsServerUsed: String?
        let rttMs: Double
        let error: String?
    }

    /// Resolves a hostname to an IPv4 (or IPv6 fallback) address respecting the active routing / TUN-bypass config.
    static func resolveHost(
        _ host: String,
        routing: EffectiveRoutingConfig,
        timeout: TimeInterval = 2.0
    ) async -> ResolveOutcome {
        let cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if IPUtils.isIPAddress(cleaned) {
            return ResolveOutcome(
                ip: cleaned,
                isFakeIP: IPUtils.isFakeIP(cleaned),
                dnsServerUsed: nil,
                rttMs: 0,
                error: nil
            )
        }

        if let boundIf = routing.boundInterface {
            let servers = routing.bypassDNSServers.isEmpty ? ["223.5.5.5", "119.29.29.29", "8.8.8.8"] : routing.bypassDNSServers
            var lastError = "绕过 TUN 解析超时"
            for server in servers {
                let res = await queryDNS(
                    domain: cleaned,
                    recordType: .A,
                    serverIP: server,
                    boundInterface: boundIf,
                    timeout: timeout
                )
                if let firstA = res.records.first(where: { $0.type == "A" && !IPUtils.isFakeIP($0.value) }) {
                    return ResolveOutcome(
                        ip: firstA.value,
                        isFakeIP: false,
                        dnsServerUsed: server,
                        rttMs: res.rttMs ?? 0,
                        error: nil
                    )
                }
                if let err = res.error {
                    lastError = "\(server): \(err)"
                } else if res.records.isEmpty {
                    lastError = "\(server): 无 A 记录"
                }
            }
            return ResolveOutcome(
                ip: nil,
                isFakeIP: false,
                dnsServerUsed: servers.first,
                rttMs: 0,
                error: "直连 DNS 解析失败 (\(lastError))"
            )
        } else {
            return await resolveSystem(host: cleaned)
        }
    }

    /// Resolves via macOS system getaddrinfo (follows system DNS / TUN Fake-IP if enabled).
    static func resolveSystem(host: String) async -> ResolveOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let start = DispatchTime.now().uptimeNanoseconds
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM

                var resPtr: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &resPtr)
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

                guard status == 0, let first = resPtr else {
                    let msg = String(cString: gai_strerror(status))
                    continuation.resume(returning: ResolveOutcome(
                        ip: nil, isFakeIP: false, dnsServerUsed: "system", rttMs: elapsedMs, error: msg
                    ))
                    return
                }
                defer { freeaddrinfo(resPtr) }

                var ipv4Result: String?
                var ipv6Result: String?
                var ptr: UnsafeMutablePointer<addrinfo>? = first
                while let curr = ptr {
                    if let addr = curr.pointee.ai_addr {
                        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(addr, curr.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip = String(cString: buf)
                            if curr.pointee.ai_family == AF_INET && ipv4Result == nil {
                                ipv4Result = ip
                            } else if curr.pointee.ai_family == AF_INET6 && ipv6Result == nil {
                                ipv6Result = ip
                            }
                        }
                    }
                    ptr = curr.pointee.ai_next
                }

                let chosen = ipv4Result ?? ipv6Result
                if let ip = chosen {
                    continuation.resume(returning: ResolveOutcome(
                        ip: ip,
                        isFakeIP: IPUtils.isFakeIP(ip),
                        dnsServerUsed: "system",
                        rttMs: elapsedMs,
                        error: nil
                    ))
                } else {
                    continuation.resume(returning: ResolveOutcome(
                        ip: nil, isFakeIP: false, dnsServerUsed: "system", rttMs: elapsedMs, error: "无解析记录"
                    ))
                }
            }
        }
    }

    /// Queries system resolver for all A/AAAA records (for DNS Compare view).
    static func querySystemAll(domain: String, recordType: DNSRecordType) async -> DNSQueryResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let start = DispatchTime.now().uptimeNanoseconds
                var hints = addrinfo()
                switch recordType {
                case .A: hints.ai_family = AF_INET
                case .AAAA: hints.ai_family = AF_INET6
                default: hints.ai_family = AF_UNSPEC
                }
                hints.ai_socktype = SOCK_STREAM

                var resPtr: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(domain, nil, &hints, &resPtr)
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

                guard status == 0, let first = resPtr else {
                    let msg = String(cString: gai_strerror(status))
                    continuation.resume(returning: DNSQueryResult(
                        serverName: "系统默认解析",
                        serverAddress: "System (getaddrinfo)",
                        queryMode: "跟随系统/TUN",
                        records: [],
                        rttMs: elapsedMs,
                        error: msg,
                        containsFakeIP: false
                    ))
                    return
                }
                defer { freeaddrinfo(resPtr) }

                var seen = Set<String>()
                var records: [DNSAnswerRecord] = []
                var ptr: UnsafeMutablePointer<addrinfo>? = first
                while let curr = ptr {
                    if let addr = curr.pointee.ai_addr {
                        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(addr, curr.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip = String(cString: buf)
                            if !seen.contains(ip) {
                                seen.insert(ip)
                                let typeStr = curr.pointee.ai_family == AF_INET6 ? "AAAA" : "A"
                                records.append(DNSAnswerRecord(
                                    type: typeStr,
                                    value: ip,
                                    ttl: 0,
                                    isFakeIP: IPUtils.isFakeIP(ip)
                                ))
                            }
                        }
                    }
                    ptr = curr.pointee.ai_next
                }

                let hasFake = records.contains(where: { $0.isFakeIP })
                continuation.resume(returning: DNSQueryResult(
                    serverName: "系统默认解析",
                    serverAddress: "System (getaddrinfo)",
                    queryMode: "跟随系统/TUN",
                    records: records,
                    rttMs: elapsedMs,
                    error: records.isEmpty ? "无记录" : nil,
                    containsFakeIP: hasFake
                ))
            }
        }
    }

    /// Sends a raw RFC 1035 DNS query over UDP port 53, optionally bound to a physical interface via IP_BOUND_IF.
    static func queryDNS(
        domain: String,
        recordType: DNSRecordType,
        serverIP: String,
        serverName: String? = nil,
        boundInterface: String?,
        timeout: TimeInterval = 2.5
    ) async -> DNSQueryResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let sName = serverName ?? serverIP
                let modeLabel = boundInterface != nil ? "直连 \(boundInterface!)" : "跟随系统"

                let txid = UInt16.random(in: 1...65534)
                guard let packet = buildQueryPacket(domain: domain, qtype: recordType.qtypeCode, txid: txid) else {
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: nil, error: "域名格式无效", containsFakeIP: false
                    ))
                    return
                }

                let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                guard fd >= 0 else {
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: nil, error: "创建 UDP 套接字失败", containsFakeIP: false
                    ))
                    return
                }
                defer { Darwin.close(fd) }

                if let iface = boundInterface {
                    var idx = if_nametoindex(iface)
                    guard idx != 0 else {
                        continuation.resume(returning: DNSQueryResult(
                            serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                            records: [], rttMs: nil, error: "找不到网卡 \(iface)", containsFakeIP: false
                        ))
                        return
                    }
                    let rc = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
                    if rc != 0 {
                        let errStr = String(cString: strerror(errno))
                        continuation.resume(returning: DNSQueryResult(
                            serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                            records: [], rttMs: nil, error: "绑定网卡 \(iface) 失败: \(errStr)", containsFakeIP: false
                        ))
                        return
                    }
                }

                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = UInt16(53).bigEndian
                guard serverIP.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: nil, error: "DNS 服务器 IP 无效", containsFakeIP: false
                    ))
                    return
                }

                let start = DispatchTime.now().uptimeNanoseconds

                let sentBytes = packet.withUnsafeBytes { rawBuf -> ssize_t in
                    withUnsafePointer(to: &addr) { addrPtr in
                        addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                            Darwin.sendto(fd, rawBuf.baseAddress, packet.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }

                guard sentBytes == packet.count else {
                    let errStr = String(cString: strerror(errno))
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: nil, error: "发送失败: \(errStr)", containsFakeIP: false
                    ))
                    return
                }

                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let timeoutMs = Int32(max(200, timeout * 1000))
                let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

                if pollRes == 0 {
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: elapsedMs, error: "查询超时", containsFakeIP: false
                    ))
                    return
                }
                if pollRes < 0 {
                    let errStr = String(cString: strerror(errno))
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: elapsedMs, error: "轮询失败: \(errStr)", containsFakeIP: false
                    ))
                    return
                }

                var recvBuf = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.recv(fd, &recvBuf, recvBuf.count, 0)
                guard n >= 12 else {
                    continuation.resume(returning: DNSQueryResult(
                        serverName: sName, serverAddress: serverIP, queryMode: modeLabel,
                        records: [], rttMs: elapsedMs, error: "响应包异常", containsFakeIP: false
                    ))
                    return
                }

                let responseData = Data(recvBuf[0..<n])
                let parsed = parseResponsePacket(responseData, expectedTxid: txid)
                let hasFake = parsed.records.contains(where: { $0.isFakeIP })

                continuation.resume(returning: DNSQueryResult(
                    serverName: sName,
                    serverAddress: serverIP,
                    queryMode: modeLabel,
                    records: parsed.records,
                    rttMs: elapsedMs,
                    error: parsed.error,
                    containsFakeIP: hasFake
                ))
            }
        }
    }

    // MARK: - RFC 1035 Packet Codec

    private static func buildQueryPacket(domain: String, qtype: UInt16, txid: UInt16) -> Data? {
        let trimmed = domain.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        guard !trimmed.isEmpty else { return nil }
        let labels = trimmed.split(separator: ".")
        guard !labels.isEmpty else { return nil }

        var data = Data()
        // Header (12 bytes): TXID, Flags(0x0100 = RD), QDCOUNT=1, AN=0, NS=0, AR=0
        appendUInt16(&data, txid)
        appendUInt16(&data, 0x0100)
        appendUInt16(&data, 1)
        appendUInt16(&data, 0)
        appendUInt16(&data, 0)
        appendUInt16(&data, 0)

        for label in labels {
            let bytes = Array(label.utf8)
            guard bytes.count <= 63 else { return nil }
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        data.append(0x00)
        appendUInt16(&data, qtype)
        appendUInt16(&data, 1) // IN
        return data
    }

    private static func parseResponsePacket(_ data: Data, expectedTxid: UInt16) -> (records: [DNSAnswerRecord], error: String?) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return ([], "DNS 响应过短") }

        let txid = readUInt16(bytes, at: 0)
        if txid != expectedTxid {
            return ([], "事务 ID 不匹配")
        }

        let flags = readUInt16(bytes, at: 2)
        let rcode = flags & 0x000F
        if rcode != 0 {
            let rcodeMsg: String
            switch rcode {
            case 1: rcodeMsg = "FORMERR (格式错误)"
            case 2: rcodeMsg = "SERVFAIL (服务器失败)"
            case 3: rcodeMsg = "NXDOMAIN (域名不存在)"
            case 4: rcodeMsg = "NOTIMP (不支持)"
            case 5: rcodeMsg = "REFUSED (拒绝查询)"
            default: rcodeMsg = "RCODE \(rcode)"
            }
            return ([], rcodeMsg)
        }

        let qdCount = Int(readUInt16(bytes, at: 4))
        let anCount = Int(readUInt16(bytes, at: 6))

        var offset = 12
        // Skip questions
        for _ in 0..<qdCount {
            guard let next = skipName(bytes, offset: offset) else { return ([], "解析 Question 失败") }
            offset = next + 4
            if offset > bytes.count { return ([], "数据包截断") }
        }

        var records: [DNSAnswerRecord] = []
        for _ in 0..<anCount {
            guard let afterName = skipName(bytes, offset: offset) else { break }
            offset = afterName
            guard offset + 10 <= bytes.count else { break }

            let rtype = readUInt16(bytes, at: offset)
            let ttl = readUInt32(bytes, at: offset + 4)
            let rdlen = Int(readUInt16(bytes, at: offset + 8))
            offset += 10

            guard offset + rdlen <= bytes.count else { break }
            let rdataStart = offset

            switch rtype {
            case 1 where rdlen == 4: // A
                let ip = "\(bytes[rdataStart]).\(bytes[rdataStart+1]).\(bytes[rdataStart+2]).\(bytes[rdataStart+3])"
                records.append(DNSAnswerRecord(type: "A", value: ip, ttl: ttl, isFakeIP: IPUtils.isFakeIP(ip)))

            case 28 where rdlen == 16: // AAAA
                var addr6 = in6_addr()
                withUnsafeMutableBytes(of: &addr6) { dst in
                    for i in 0..<16 { dst[i] = bytes[rdataStart + i] }
                }
                var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                if inet_ntop(AF_INET6, &addr6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                    let ip6 = String(cString: buf)
                    records.append(DNSAnswerRecord(type: "AAAA", value: ip6, ttl: ttl, isFakeIP: false))
                }

            case 5: // CNAME
                if let name = readName(bytes, offset: rdataStart) {
                    records.append(DNSAnswerRecord(type: "CNAME", value: name.name, ttl: ttl, isFakeIP: false))
                }

            case 2: // NS
                if let name = readName(bytes, offset: rdataStart) {
                    records.append(DNSAnswerRecord(type: "NS", value: name.name, ttl: ttl, isFakeIP: false))
                }

            case 15 where rdlen >= 3: // MX
                let pref = readUInt16(bytes, at: rdataStart)
                if let name = readName(bytes, offset: rdataStart + 2) {
                    records.append(DNSAnswerRecord(type: "MX", value: "\(pref) \(name.name)", ttl: ttl, isFakeIP: false))
                }

            case 16: // TXT
                var txtOffset = rdataStart
                var parts: [String] = []
                while txtOffset < rdataStart + rdlen {
                    let len = Int(bytes[txtOffset])
                    txtOffset += 1
                    if txtOffset + len <= rdataStart + rdlen {
                        let str = String(bytes: bytes[txtOffset..<(txtOffset + len)], encoding: .utf8) ?? ""
                        parts.append(str)
                    }
                    txtOffset += len
                }
                records.append(DNSAnswerRecord(type: "TXT", value: parts.joined(), ttl: ttl, isFakeIP: false))

            default:
                break
            }

            offset += rdlen
        }

        return (records, records.isEmpty ? "无匹配记录" : nil)
    }

    private static func skipName(_ bytes: [UInt8], offset: Int) -> Int? {
        var idx = offset
        var guardLoops = 0
        while idx < bytes.count && guardLoops < 128 {
            guardLoops += 1
            let len = bytes[idx]
            if len == 0 {
                return idx + 1
            } else if (len & 0xC0) == 0xC0 {
                return idx + 2
            } else {
                idx += 1 + Int(len)
            }
        }
        return nil
    }

    private static func readName(_ bytes: [UInt8], offset: Int) -> (name: String, nextOffset: Int)? {
        var labels: [String] = []
        var idx = offset
        var jumped = false
        var finalNext = offset
        var guardLoops = 0

        while idx < bytes.count && guardLoops < 128 {
            guardLoops += 1
            let len = bytes[idx]
            if len == 0 {
                if !jumped { finalNext = idx + 1 }
                break
            } else if (len & 0xC0) == 0xC0 {
                guard idx + 1 < bytes.count else { return nil }
                let ptr = (Int(len & 0x3F) << 8) | Int(bytes[idx + 1])
                if !jumped {
                    finalNext = idx + 2
                    jumped = true
                }
                idx = ptr
            } else {
                let start = idx + 1
                let end = start + Int(len)
                guard end <= bytes.count else { return nil }
                if let label = String(bytes: bytes[start..<end], encoding: .utf8) {
                    labels.append(label)
                }
                idx = end
                if !jumped { finalNext = idx }
            }
        }
        return (labels.joined(separator: "."), finalNext)
    }

    private static func appendUInt16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func readUInt16(_ bytes: [UInt8], at i: Int) -> UInt16 {
        (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])
    }

    private static func readUInt32(_ bytes: [UInt8], at i: Int) -> UInt32 {
        (UInt32(bytes[i]) << 24) | (UInt32(bytes[i + 1]) << 16) | (UInt32(bytes[i + 2]) << 8) | UInt32(bytes[i + 3])
    }
}
