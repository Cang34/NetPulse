import Foundation

enum HTTPTLSEngine {
    static func inspect(
        rawURL: String,
        timeout: TimeInterval,
        followRedirects: Bool,
        ignoreCertErrors: Bool,
        routing: EffectiveRoutingConfig,
        tunIPCheck: @escaping @Sendable (String?) -> Bool
    ) async -> HTTPTLSResult {
        var normalized = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.lowercased().hasPrefix("http://") && !normalized.lowercased().hasPrefix("https://") {
            normalized = "https://" + normalized
        }

        guard let urlObj = URL(string: normalized), let host = urlObj.host, !host.isEmpty else {
            return makeError(url: normalized, boundInterface: routing.boundInterface, message: "URL 格式无效")
        }

        let isHTTPS = urlObj.scheme?.lowercased() == "https"
        let port = urlObj.port ?? (isHTTPS ? 443 : 80)

        var args: [String] = [
            "-sS", "-v",
            "-o", "/dev/null",
            "--connect-timeout", "\(Int(max(2, timeout)))",
            "--max-time", "\(Int(max(4, timeout * 2)))"
        ]

        if followRedirects {
            args.append("-L")
            args.append(contentsOf: ["--max-redirs", "10"])
        }
        if ignoreCertErrors {
            args.append("-k")
        }

        var preResolvedIP: String? = nil
        var preDnsMs: Double = 0
        var preIsFakeIP = false

        if let iface = routing.boundInterface, !iface.isEmpty {
            args.append(contentsOf: ["--interface", iface, "--noproxy", "*"])
            if !IPUtils.isIPAddress(host) {
                let dns = await BoundDNSResolver.resolveHost(host, routing: routing, timeout: min(timeout, 3.0))
                guard let ip = dns.ip else {
                    return makeError(url: normalized, boundInterface: iface, message: dns.error ?? "直连 DNS 解析失败")
                }
                preResolvedIP = ip
                preDnsMs = dns.rttMs
                preIsFakeIP = dns.isFakeIP
                let resolveHost = IPUtils.isIPv6(ip) ? "[\(ip)]" : ip
                args.append(contentsOf: ["--resolve", "\(host):\(port):\(resolveHost)"])
            } else {
                preResolvedIP = host
                preIsFakeIP = IPUtils.isFakeIP(host)
            }
        }

        let writeOutFormat = [
            "HTTP_CODE=%{http_code}",
            "HTTP_VER=%{http_version}",
            "FINAL_URL=%{url_effective}",
            "REMOTE_IP=%{remote_ip}",
            "LOCAL_IP=%{local_ip}",
            "T_DNS=%{time_namelookup}",
            "T_CONNECT=%{time_connect}",
            "T_APPCONNECT=%{time_appconnect}",
            "T_STARTTRANSFER=%{time_starttransfer}",
            "T_TOTAL=%{time_total}",
            "SIZE_DL=%{size_download}"
        ].joined(separator: "\n")

        args.append(contentsOf: ["-w", writeOutFormat, normalized])

        let res = await ShellRunner.run(executable: "/usr/bin/curl", arguments: args, timeout: max(10, timeout * 2 + 4))

        var meta: [String: String] = [:]
        for line in res.stdout.split(separator: "\n") {
            if let eq = line.firstIndex(of: "=") {
                let k = String(line[..<eq])
                let v = String(line[line.index(after: eq)...])
                meta[k] = v
            }
        }

        let statusCode = Int(meta["HTTP_CODE"] ?? "0") ?? 0
        let httpVer = meta["HTTP_VER"] ?? ""
        let finalURL = meta["FINAL_URL"] ?? normalized
        let remoteIP = (meta["REMOTE_IP"] ?? "").isEmpty ? (preResolvedIP ?? "") : (meta["REMOTE_IP"] ?? "")
        let localIP = meta["LOCAL_IP"] ?? ""

        let tDns = (Double(meta["T_DNS"] ?? "0") ?? 0) * 1000.0
        let tConnect = (Double(meta["T_CONNECT"] ?? "0") ?? 0) * 1000.0
        let tAppConnect = (Double(meta["T_APPCONNECT"] ?? "0") ?? 0) * 1000.0
        let tStartTransfer = (Double(meta["T_STARTTRANSFER"] ?? "0") ?? 0) * 1000.0
        let tTotal = (Double(meta["T_TOTAL"] ?? "0") ?? 0) * 1000.0
        let sizeDL = Int(Double(meta["SIZE_DL"] ?? "0") ?? 0)

        let effectiveDnsMs = preResolvedIP != nil && preDnsMs > 0 ? preDnsMs : tDns
        let tcpMs = max(0, tConnect - tDns)
        let tlsMs = tAppConnect > tConnect ? max(0, tAppConnect - tConnect) : 0
        let handDone = max(tConnect, tAppConnect)
        let ttfbMs = tStartTransfer > handDone ? max(0, tStartTransfer - handDone) : 0
        let transferMs = tTotal > tStartTransfer ? max(0, tTotal - tStartTransfer) : 0
        let effectiveTotalMs = (preResolvedIP != nil && preDnsMs > 0) ? (tTotal + preDnsMs) : tTotal

        let parsedVerbose = parseCurlVerbose(res.stderr)
        let isFake = preIsFakeIP || IPUtils.isFakeIP(remoteIP)
        let usedTun = isFake || tunIPCheck(localIP)

        var errMsg: String? = nil
        if res.exitCode != 0 && statusCode == 0 {
            errMsg = extractCurlError(res.stderr) ?? "请求失败 (curl exit \(res.exitCode))"
        }

        return HTTPTLSResult(
            url: normalized,
            finalURL: finalURL,
            statusCode: statusCode,
            httpVersion: httpVer,
            resolvedIP: remoteIP,
            localIP: localIP,
            boundInterface: routing.boundInterface,
            usedTUN: usedTun,
            isFakeIP: isFake,
            dnsMs: effectiveDnsMs,
            tcpMs: tcpMs,
            tlsMs: tlsMs,
            ttfbMs: ttfbMs,
            transferMs: transferMs,
            totalMs: effectiveTotalMs,
            downloadBytes: sizeDL,
            headers: parsedVerbose.headers,
            redirectChain: parsedVerbose.redirects,
            tlsInfo: parsedVerbose.tlsInfo,
            error: errMsg
        )
    }

    private static func makeError(url: String, boundInterface: String?, message: String) -> HTTPTLSResult {
        HTTPTLSResult(
            url: url, finalURL: url, statusCode: 0, httpVersion: "",
            resolvedIP: "", localIP: "", boundInterface: boundInterface,
            usedTUN: false, isFakeIP: false,
            dnsMs: 0, tcpMs: 0, tlsMs: 0, ttfbMs: 0, transferMs: 0, totalMs: 0,
            downloadBytes: 0, headers: [], redirectChain: [], tlsInfo: nil, error: message
        )
    }

    private struct VerboseParsed {
        var headers: [(String, String)] = []
        var redirects: [String] = []
        var tlsInfo: TLSCertificateInfo?
    }

    private static func parseCurlVerbose(_ stderr: String) -> VerboseParsed {
        var result = VerboseParsed()
        var currentHeaders: [(String, String)] = []
        var protoVer = ""
        var cipher = ""
        var subject = ""
        var issuer = ""
        var startDateRaw = ""
        var expireDateRaw = ""
        var sanMatch = ""
        var verifyStatus = ""

        for rawLine in stderr.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))

            if line.hasPrefix("< HTTP/") {
                // Start of a new response (could be after redirect)
                currentHeaders = []
                currentHeaders.append(("Status", String(line.dropFirst(2))))
            } else if line.hasPrefix("< ") {
                let headerBody = String(line.dropFirst(2))
                if let colon = headerBody.firstIndex(of: ":") {
                    let k = String(headerBody[..<colon]).trimmingCharacters(in: .whitespaces)
                    let v = String(headerBody[headerBody.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !k.isEmpty {
                        currentHeaders.append((k, v))
                        if k.lowercased() == "location" {
                            result.redirects.append(v)
                        }
                    }
                }
            } else if line.hasPrefix("* SSL connection using ") {
                let body = line.replacingOccurrences(of: "* SSL connection using ", with: "")
                let parts = body.components(separatedBy: " / ")
                if parts.count >= 1 { protoVer = parts[0].trimmingCharacters(in: .whitespaces) }
                if parts.count >= 2 { cipher = parts[1].trimmingCharacters(in: .whitespaces) }
            } else if line.hasPrefix("*  subject: ") {
                subject = line.replacingOccurrences(of: "*  subject: ", with: "").trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("*  issuer: ") {
                issuer = line.replacingOccurrences(of: "*  issuer: ", with: "").trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("*  start date: ") {
                startDateRaw = line.replacingOccurrences(of: "*  start date: ", with: "").trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("*  expire date: ") {
                expireDateRaw = line.replacingOccurrences(of: "*  expire date: ", with: "").trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("*  subjectAltName: ") {
                sanMatch = line.replacingOccurrences(of: "*  subjectAltName: ", with: "").trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("*  SSL certificate ") {
                verifyStatus = line.replacingOccurrences(of: "*  SSL certificate ", with: "").trimmingCharacters(in: .whitespaces)
            }
        }

        result.headers = currentHeaders

        if !subject.isEmpty || !protoVer.isEmpty {
            let cn = extractCN(from: subject)
            let expireDate = parseOpenSSLDate(expireDateRaw)
            let daysLeft: Int? = expireDate.map { Calendar.current.dateComponents([.day], from: Date(), to: $0).day ?? 0 }

            result.tlsInfo = TLSCertificateInfo(
                protocolVersion: protoVer,
                cipherSuite: cipher,
                subject: subject,
                commonName: cn,
                issuer: issuer,
                startDateRaw: startDateRaw,
                expireDateRaw: expireDateRaw,
                expireDate: expireDate,
                daysRemaining: daysLeft,
                sanMatch: sanMatch,
                verifyStatus: verifyStatus.isEmpty ? "已协商" : verifyStatus
            )
        }
        return result
    }

    private static func extractCN(from subject: String) -> String {
        for part in subject.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("CN=") {
                return String(trimmed.dropFirst(3))
            }
        }
        return subject
    }

    private static func parseOpenSSLDate(_ str: String) -> Date? {
        let normalized = str.replacingOccurrences(of: "  ", with: " ")
        let fmts = ["MMM d HH:mm:ss yyyy zzz", "MMM dd HH:mm:ss yyyy zzz"]
        for fmt in fmts {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = fmt
            if let d = df.date(from: normalized) {
                return d
            }
        }
        return nil
    }

    private static func extractCurlError(_ stderr: String) -> String? {
        for line in stderr.split(separator: "\n").reversed() {
            let s = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("curl:") {
                return s
            }
        }
        return nil
    }
}
