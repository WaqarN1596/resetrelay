import CryptoKit
import Foundation

public enum CodexCLIError: Error, LocalizedError, Equatable, Sendable {
    case cliNotFound(String)
    case processStart(String)
    case timeout(String)
    case rpcError(String)
    case malformedResponse(String)
    case unauthenticated
    case incompatibleProtocol(String)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound(let msg): return msg
        case .processStart(let msg): return "Could not start codex app-server: \(msg)"
        case .timeout(let method): return "Timed out waiting for \(method)."
        case .rpcError(let msg): return "Codex CLI RPC error: \(msg)"
        case .malformedResponse(let msg): return "Unexpected Codex CLI response: \(msg)"
        case .unauthenticated: return "Not signed in to Codex CLI. Run `codex login` in Terminal."
        case .incompatibleProtocol(let msg): return "Incompatible Codex CLI protocol: \(msg)"
        }
    }
}

public protocol PersonalCodexFetching: Sendable {
    func fetchPersonalSnapshot(customExecutablePath: String?, now: Date) async -> PersonalAccountSnapshot
}

/// Strictly read-only, short-lived stdio JSON-RPC client for the local `codex app-server`.
/// Only calls `initialize`, `account/read`, and `account/rateLimits/read`.
/// Spawns on demand, enforces a tight wall-clock deadline, and reaps the child immediately.
public struct CodexCLIClient: PersonalCodexFetching, AutoRedemptionExecuting, Sendable {
    public let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 8) {
        self.timeoutSeconds = timeoutSeconds
    }

    /// Builds a clean subprocess environment containing Homebrew, npm, standalone, and
    /// Node.js version-manager directories so `#!/usr/bin/env node` wrappers work when
    /// ResetRelay is launched from Finder/Spotlight/launchd with a minimal PATH.
    public static func buildSubprocessEnvironment(
        executableURL: URL? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: String] {
        var env = baseEnvironment
        var searchDirs: [String] = []

        if let executableURL {
            searchDirs.append(executableURL.deletingLastPathComponent().path)
            let resolved = executableURL.resolvingSymlinksInPath()
            let resolvedDir = resolved.deletingLastPathComponent().path
            if !searchDirs.contains(resolvedDir) {
                searchDirs.append(resolvedDir)
            }
        }

        let standardDirs = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".npm-global/bin").path,
            homeDirectory.appendingPathComponent(".volta/bin").path,
            homeDirectory.appendingPathComponent(".asdf/shims").path,
            homeDirectory.appendingPathComponent(".nodenv/shims").path,
            homeDirectory.appendingPathComponent(".fnm/aliases/default/bin").path
        ]
        searchDirs.append(contentsOf: standardDirs)
        searchDirs.append(contentsOf: nvmNodeBinDirectories(homeDirectory: homeDirectory))

        let existingPath = (baseEnvironment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        searchDirs.append(contentsOf: existingPath)
        searchDirs.append(contentsOf: ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])

        var seen = Set<String>()
        let uniqueDirs = searchDirs.filter { dir in
            !dir.isEmpty && seen.insert(dir).inserted
        }
        env["PATH"] = uniqueDirs.joined(separator: ":")
        return env
    }

    private static func nvmNodeBinDirectories(homeDirectory: URL) -> [String] {
        let versionsDir = homeDirectory.appendingPathComponent(".nvm/versions/node")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: versionsDir.path) else {
            return []
        }
        return entries
            .sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending })
            .map { versionsDir.appendingPathComponent($0).appendingPathComponent("bin").path }
    }

    public static func discoverExecutable(
        customPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }

        if let envExec = environment["CODEX_EXECUTABLE"], !envExec.isEmpty,
           FileManager.default.isExecutableFile(atPath: envExec) {
            return URL(fileURLWithPath: envExec)
        }

        let pathCandidates = (environment["PATH"] ?? "")
            .split(separator: ":")
            .filter { $0.hasPrefix("/") }
            .map { String($0) + "/codex" }

        let nvmCandidates = nvmNodeBinDirectories(homeDirectory: homeDirectory).map { "\($0)/codex" }

        let standardCandidates = pathCandidates + [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            homeDirectory.appendingPathComponent(".local/bin/codex").path,
            homeDirectory.appendingPathComponent(".npm-global/bin/codex").path,
            homeDirectory.appendingPathComponent(".volta/bin/codex").path,
            homeDirectory.appendingPathComponent(".asdf/shims/codex").path,
            homeDirectory.appendingPathComponent(".nodenv/shims/codex").path,
            homeDirectory.appendingPathComponent(".fnm/aliases/default/bin/codex").path
        ] + nvmCandidates + [
            "/Applications/Codex.app/Contents/Resources/codex",
            homeDirectory.appendingPathComponent("Applications/Codex.app/Contents/Resources/codex").path
        ]

        return standardCandidates
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            .map { URL(fileURLWithPath: $0) }
    }

    public static func detectCLIVersion(executableURL: URL, timeout: TimeInterval = 3) -> String? {
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = ["--version"]
        proc.environment = buildSubprocessEnvironment(executableURL: executableURL)
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false) ? text : nil
    }

    public func fetchPersonalSnapshot(customExecutablePath: String? = nil, now: Date = Date()) async -> PersonalAccountSnapshot {
        guard let executableURL = Self.discoverExecutable(customPath: customExecutablePath) else {
            let msg = (customExecutablePath?.isEmpty == false)
                ? "Custom Codex CLI path is not executable."
                : "Codex CLI not found. Install it or set a custom path in Settings."
            return PersonalAccountSnapshot(sampledAt: now, connectionState: .cliNotFound, errorMessage: msg)
        }

        let cliVersion = Self.detectCLIVersion(executableURL: executableURL)

        do {
            let (accountJSON, rateLimitsJSON) = try Self.runReadOnlySession(
                executableURL: executableURL,
                timeout: timeoutSeconds
            )
            let parsedAccount = try Self.parseAccountResponse(data: accountJSON)
            if parsedAccount.accountType == nil {
                return PersonalAccountSnapshot(
                    sampledAt: now,
                    cliVersion: cliVersion,
                    connectionState: .unauthenticated,
                    errorMessage: "Not signed in to Codex CLI. Run `codex login` in Terminal."
                )
            }
            let parsedLimits = try Self.parseRateLimitsResponse(data: rateLimitsJSON)

            return PersonalAccountSnapshot(
                sampledAt: now,
                accountKey: parsedAccount.accountKey ?? parsedLimits.accountKey,
                accountType: parsedAccount.accountType,
                planType: parsedAccount.planType ?? parsedLimits.planType,
                windows: parsedLimits.windows,
                availableBankedCreditCount: parsedLimits.availableBankedCreditCount,
                bankedCredits: parsedLimits.bankedCredits,
                ordinaryUsageAllowed: parsedLimits.ordinaryUsageAllowed,
                cliVersion: cliVersion,
                connectionState: .connected,
                errorMessage: nil
            )
        } catch let err as CodexCLIError {
            let state: AccountConnectionState
            switch err {
            case .cliNotFound: state = .cliNotFound
            case .unauthenticated: state = .unauthenticated
            case .incompatibleProtocol: state = .incompatibleProtocol
            default: state = .error
            }
            return PersonalAccountSnapshot(
                sampledAt: now,
                cliVersion: cliVersion,
                connectionState: state,
                errorMessage: err.errorDescription
            )
        } catch {
            return PersonalAccountSnapshot(
                sampledAt: now,
                cliVersion: cliVersion,
                connectionState: .error,
                errorMessage: error.localizedDescription
            )
        }
    }

    // MARK: - Short-lived stdio JSON-RPC session (strictly read-only)

    /// Redacts email-like strings and common token formats from subprocess diagnostics
    /// before displaying them in the UI or storing error strings.
    public static func sanitizeDiagnostic(_ raw: String?, maxLength: Int = 240) -> String {
        var cleaned = TextSanitizer.clean(raw, maxLength: maxLength * 2)
        guard !cleaned.isEmpty else { return "" }

        let patterns: [(String, String)] = [
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "[redacted-email]"),
            (#"(?i)bearer\s+[A-Za-z0-9._\-]+"#, "Bearer [redacted]"),
            (#"\bsk-[A-Za-z0-9_\-]{12,}\b"#, "[redacted-token]"),
            (#"\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\b"#, "[redacted-jwt]")
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(cleaned.startIndex..., in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: replacement)
            }
        }
        return TextSanitizer.clean(cleaned, maxLength: maxLength)
    }

    private static func runReadOnlySession(executableURL: URL, timeout: TimeInterval) throws -> (Data, Data) {
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = ["app-server"]
        proc.environment = buildSubprocessEnvironment(executableURL: executableURL)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
        } catch {
            throw CodexCLIError.processStart(error.localizedDescription)
        }

        // Always terminate and reap child process on exit.
        defer {
            try? stdinPipe.fileHandleForWriting.close()
            if proc.isRunning {
                proc.terminate()
                let killDeadline = Date().addingTimeInterval(0.5)
                while proc.isRunning && Date() < killDeadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
            proc.waitUntilExit()
        }

        let deadline = Date().addingTimeInterval(timeout)
        let reader = LineBufferReader(handle: stdoutPipe.fileHandleForReading)

        func sendRequest(id: Int, method: String, params: [String: Any]) throws -> Data {
            let payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": id,
                "method": method,
                "params": params
            ]
            var encoded = try JSONSerialization.data(withJSONObject: payload)
            encoded.append(0x0A) // newline-delimited JSON-RPC
            stdinPipe.fileHandleForWriting.write(encoded)

            while Date() < deadline {
                let remaining = max(0.05, deadline.timeIntervalSinceNow)
                guard let line = reader.readLine(timeout: remaining) else {
                    if !proc.isRunning {
                        let stderrData = stderrPipe.fileHandleForReading.availableData
                        let stderrSnippet = sanitizeDiagnostic(String(data: stderrData, encoding: .utf8), maxLength: 240)
                        if stderrSnippet.lowercased().contains("node: no such file") {
                            throw CodexCLIError.rpcError("Node.js was not found in PATH for the Codex CLI wrapper. Ensure Node.js is installed or set a custom executable path.")
                        }
                        if !stderrSnippet.isEmpty {
                            throw CodexCLIError.rpcError("codex app-server exited (code \(proc.terminationStatus)): \(stderrSnippet)")
                        }
                        throw CodexCLIError.rpcError("codex app-server exited unexpectedly (code \(proc.terminationStatus)).")
                    }
                    throw CodexCLIError.timeout(method)
                }
                guard !line.isEmpty,
                      let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    continue
                }
                // Ignore server notifications without matching id
                guard let respID = obj["id"] as? Int, respID == id else {
                    continue
                }
                if let errObj = obj["error"] as? [String: Any] {
                    let msg = (errObj["message"] as? String) ?? "RPC error"
                    if msg.lowercased().contains("unauth") || msg.lowercased().contains("login") {
                        throw CodexCLIError.unauthenticated
                    }
                    if msg.lowercased().contains("method not found") || msg.lowercased().contains("unknown method") {
                        throw CodexCLIError.incompatibleProtocol(msg)
                    }
                    throw CodexCLIError.rpcError(msg)
                }
                guard let result = obj["result"] else {
                    throw CodexCLIError.malformedResponse("Missing result for \(method)")
                }
                return try JSONSerialization.data(withJSONObject: result)
            }
            throw CodexCLIError.timeout(method)
        }

        // 1. Initialize handshake (read-only)
        _ = try sendRequest(
            id: 1,
            method: "initialize",
            params: [
                "clientInfo": ["name": "resetrelay", "title": "ResetRelay", "version": "0.2.0"],
                "capabilities": ["experimentalApi": true]
            ]
        )
        // Send initialized notification (no id)
        if var initNotif = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "initialized"]) {
            initNotif.append(0x0A)
            stdinPipe.fileHandleForWriting.write(initNotif)
        }

        // 2. Read-only account & rate-limit queries
        let accountData = try sendRequest(id: 2, method: "account/read", params: [:])
        let rateLimitsData = try sendRequest(id: 3, method: "account/rateLimits/read", params: [:])
        return (accountData, rateLimitsData)
    }

    // MARK: - Explicitly Authorized Redemption (V0.4)

    /// Re-verifies account identity and exact credit availability inside the same short-lived
    /// app-server session before calling `account/rateLimitResetCredit/consume`.
    /// Never omits `creditId` and fails closed on any unknown outcome.
    public func consumeResetCredit(
        creditID: String,
        idempotencyKey: String,
        expectedAccountKey: String,
        customExecutablePath: String? = nil
    ) async -> (outcome: AutoRedemptionOutcome, message: String) {
        let trimmedCredit = creditID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCredit.isEmpty, !trimmedKey.isEmpty, !expectedAccountKey.isEmpty else {
            return (.failed, "Missing credit ID, idempotency key, or authorized account key.")
        }
        guard let executableURL = Self.discoverExecutable(customPath: customExecutablePath) else {
            return (.failed, "Codex CLI not found.")
        }
        do {
            return try Self.runAuthorizedConsumeSession(
                executableURL: executableURL,
                creditID: trimmedCredit,
                idempotencyKey: trimmedKey,
                expectedAccountKey: expectedAccountKey,
                timeout: max(timeoutSeconds, 12)
            )
        } catch let err as CodexCLIError {
            if case .timeout = err {
                return (.uncertain, "Redemption timed out — reconcile against fresh account state before retrying.")
            }
            return (.failed, err.errorDescription ?? "Redemption failed.")
        } catch {
            return (.uncertain, "Uncertain redemption result: \(error.localizedDescription)")
        }
    }

    public static func parseConsumeOutcome(data: Data) throws -> AutoRedemptionOutcome {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["outcome"] as? String else {
            throw CodexCLIError.malformedResponse("Missing outcome field in consume response.")
        }
        switch raw {
        case "reset": return .reset
        case "alreadyRedeemed": return .alreadyRedeemed
        case "nothingToReset": return .nothingToReset
        case "noCredit": return .noCredit
        default:
            throw CodexCLIError.malformedResponse("Unknown consume outcome: \(raw)")
        }
    }

    private static func runAuthorizedConsumeSession(
        executableURL: URL,
        creditID: String,
        idempotencyKey: String,
        expectedAccountKey: String,
        timeout: TimeInterval
    ) throws -> (AutoRedemptionOutcome, String) {
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = ["app-server"]
        proc.environment = buildSubprocessEnvironment(executableURL: executableURL)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        try proc.run()
        defer {
            try? stdinPipe.fileHandleForWriting.close()
            if proc.isRunning {
                proc.terminate()
                let killDeadline = Date().addingTimeInterval(0.5)
                while proc.isRunning && Date() < killDeadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
            proc.waitUntilExit()
        }

        let deadline = Date().addingTimeInterval(timeout)
        let reader = LineBufferReader(handle: stdoutPipe.fileHandleForReading)

        func sendRequest(id: Int, method: String, params: [String: Any]) throws -> Data {
            let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
            var encoded = try JSONSerialization.data(withJSONObject: payload)
            encoded.append(0x0A)
            stdinPipe.fileHandleForWriting.write(encoded)

            while Date() < deadline {
                let remaining = max(0.05, deadline.timeIntervalSinceNow)
                guard let line = reader.readLine(timeout: remaining) else {
                    if !proc.isRunning {
                        let stderrData = stderrPipe.fileHandleForReading.availableData
                        let stderrSnippet = sanitizeDiagnostic(String(data: stderrData, encoding: .utf8), maxLength: 240)
                        throw CodexCLIError.rpcError(stderrSnippet.isEmpty ? "codex app-server exited (code \(proc.terminationStatus))." : stderrSnippet)
                    }
                    throw CodexCLIError.timeout(method)
                }
                guard !line.isEmpty,
                      let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let respID = obj["id"] as? Int, respID == id else { continue }
                if let errObj = obj["error"] as? [String: Any] {
                    throw CodexCLIError.rpcError((errObj["message"] as? String) ?? "RPC error")
                }
                guard let result = obj["result"] else {
                    throw CodexCLIError.malformedResponse("Missing result for \(method)")
                }
                return try JSONSerialization.data(withJSONObject: result)
            }
            throw CodexCLIError.timeout(method)
        }

        _ = try sendRequest(
            id: 1,
            method: "initialize",
            params: [
                "clientInfo": ["name": "resetrelay", "title": "ResetRelay", "version": "0.4.0"],
                "capabilities": ["experimentalApi": true]
            ]
        )
        if var initNotif = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "initialized"]) {
            initNotif.append(0x0A)
            stdinPipe.fileHandleForWriting.write(initNotif)
        }

        // Re-verify active account identity inside the same session
        let accountData = try sendRequest(id: 2, method: "account/read", params: [:])
        let parsedAccount = try Self.parseAccountResponse(data: accountData)
        guard let activeKey = parsedAccount.accountKey, activeKey == expectedAccountKey else {
            return (.failed, "Active account no longer matches authorized account.")
        }

        // Re-verify exact credit ID is still available & unexpired
        let rateData = try sendRequest(id: 3, method: "account/rateLimits/read", params: [:])
        let parsedRates = try Self.parseRateLimitsResponse(data: rateData)
        guard let credit = parsedRates.bankedCredits.first(where: { $0.id == creditID }),
              credit.status == .available,
              credit.resetType == "codexRateLimits",
              let exp = credit.expiresAt,
              exp > Date() else {
            return (.noCredit, "Target credit is no longer available or has expired.")
        }

        // Sole write RPC — always passes explicit non-empty creditId and durable idempotencyKey
        let consumeData = try sendRequest(
            id: 4,
            method: "account/rateLimitResetCredit/consume",
            params: [
                "creditId": creditID,
                "idempotencyKey": idempotencyKey
            ]
        )
        let outcome = try Self.parseConsumeOutcome(data: consumeData)
        let message: String
        switch outcome {
        case .reset: message = "Banked reset redeemed successfully."
        case .alreadyRedeemed: message = "Banked reset was already redeemed."
        case .nothingToReset: message = "No eligible rate-limit window to reset right now."
        case .noCredit: message = "No earned banked reset credit available."
        case .uncertain: message = "Uncertain outcome — reconcile before retrying."
        case .failed: message = "Redemption failed."
        case .canceled: message = "Redemption canceled."
        }
        return (outcome, message)
    }

    // MARK: - Pure Static Decoders (unit-testable with mock JSON-RPC responses)

    public struct ParsedAccount: Sendable {
        public let accountKey: String?
        public let accountType: String?
        public let planType: String?
    }

    public static func parseAccountResponse(data: Data) throws -> ParsedAccount {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodexCLIError.malformedResponse("account/read result is not an object")
        }
        guard let account = obj["account"] as? [String: Any] else {
            return ParsedAccount(accountKey: nil, accountType: nil, planType: nil)
        }
        let type = account["type"] as? String
        let plan = account["planType"] as? String
        let email = account["email"] as? String
        let workspace = account["workspaceName"] as? String

        let rawIdentity = [type, email, workspace].compactMap { $0 }.joined(separator: "|")
        let key = rawIdentity.isEmpty ? nil : sha256Hex(rawIdentity)
        return ParsedAccount(accountKey: key, accountType: type, planType: plan)
    }

    public struct ParsedRateLimits: Sendable {
        public let accountKey: String?
        public let planType: String?
        public let windows: [AccountRateLimitWindow]
        public let availableBankedCreditCount: Int?
        public let bankedCredits: [BankedResetCredit]
        public let ordinaryUsageAllowed: Bool?
    }

    public static func parseRateLimitsResponse(data: Data) throws -> ParsedRateLimits {
        let dto = try JSONDecoder().decode(RateLimitsResponseDTO.self, from: data)
        let bucket = dto.rateLimitsByLimitId?["codex"]
            ?? dto.rateLimitsByLimitId?.values.first
            ?? dto.rateLimits

        var windows: [AccountRateLimitWindow] = []
        if let primary = bucket?.primary {
            windows.append(AccountRateLimitWindow(
                id: "primary",
                label: windowLabel(durationMins: primary.windowDurationMins, fallback: "Primary"),
                usedPercent: primary.usedPercent,
                windowDurationMins: primary.windowDurationMins,
                resetsAt: primary.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ))
        }
        if let secondary = bucket?.secondary {
            windows.append(AccountRateLimitWindow(
                id: "secondary",
                label: windowLabel(durationMins: secondary.windowDurationMins, fallback: "Secondary"),
                usedPercent: secondary.usedPercent,
                windowDurationMins: secondary.windowDurationMins,
                resetsAt: secondary.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ))
        }

        let creditsSummary = dto.rateLimitResetCredits
        let banked: [BankedResetCredit] = (creditsSummary?.credits ?? []).map { c in
            let status: BankedCreditStatus
            switch c.status.lowercased() {
            case "available": status = .available
            case "redeeming": status = .redeeming
            case "redeemed": status = .redeemed
            default: status = .unknown
            }
            return BankedResetCredit(
                id: c.id,
                resetType: c.resetType,
                status: status,
                grantedAt: Date(timeIntervalSince1970: TimeInterval(c.grantedAt)),
                expiresAt: c.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                title: c.title,
                description: c.description
            )
        }

        let accountKey = dto.accountId.map { sha256Hex("id|\($0)") }

        return ParsedRateLimits(
            accountKey: accountKey,
            planType: bucket?.planType,
            windows: windows,
            availableBankedCreditCount: creditsSummary?.availableCount,
            bankedCredits: banked,
            ordinaryUsageAllowed: dto.ordinaryUsageAllowed
        )
    }

    private static func windowLabel(durationMins: Int?, fallback: String) -> String {
        guard let mins = durationMins, mins > 0 else { return fallback }
        if mins == 300 { return "5-hour" }
        if mins == 10080 { return "Weekly" }
        if mins % 1440 == 0 { return "\(mins / 1440)-day" }
        if mins % 60 == 0 { return "\(mins / 60)-hour" }
        return "\(mins)-min"
    }

    public static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Timeout-aware line reader

private final class LineBufferReader {
    private let fd: Int32
    private var buffer = Data()

    init(handle: FileHandle) {
        self.fd = handle.fileDescriptor
    }

    func readLine(timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let nlIndex = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nlIndex)
                buffer.removeSubrange(buffer.startIndex...nlIndex)
                return line
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(max(1, min(remaining * 1000, 1000)))
            let rv = poll(&pfd, 1, ms)
            if rv == 0 { continue }
            if rv < 0 { return nil }

            var temp = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &temp, temp.count)
            if n <= 0 { return nil }
            buffer.append(contentsOf: temp[0..<n])
        }
    }
}

// MARK: - DTOs matching codex-cli 0.166.0 v2/GetAccountRateLimitsResponse.json

private struct RateLimitsResponseDTO: Decodable {
    let accountId: String?
    let ordinaryUsageAllowed: Bool?
    let rateLimits: RateLimitBucketDTO?
    let rateLimitsByLimitId: [String: RateLimitBucketDTO]?
    let rateLimitResetCredits: ResetCreditsSummaryDTO?
}

private struct RateLimitBucketDTO: Decodable {
    let planType: String?
    let primary: RateLimitWindowDTO?
    let secondary: RateLimitWindowDTO?
}

private struct RateLimitWindowDTO: Decodable {
    let usedPercent: Int
    let windowDurationMins: Int?
    let resetsAt: Int?
}

private struct ResetCreditsSummaryDTO: Decodable {
    let availableCount: Int
    let credits: [ResetCreditDTO]?
}

private struct ResetCreditDTO: Decodable {
    let id: String
    let resetType: String
    let status: String
    let grantedAt: Int
    let expiresAt: Int?
    let title: String?
    let description: String?
}
