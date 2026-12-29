import Foundation
import ResetRadarCore

/// Lightweight, zero-backend, fire-and-forget iPhone & Android notification delivery via ntfy.
/// Supports immediate alerts, advance-scheduled reminders (`X-Sequence-ID` + `X-Delay`),
/// and cancellation (`DELETE /<topic>/<sequenceID>`). Zero polling or persistent connections.
enum PhoneNotificationSender {
    enum DeliveryError: Error, LocalizedError {
        case invalidServerURL
        case unsupportedDelay
        case rateLimited
        case httpStatus(Int)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .invalidServerURL:
                return "Server URL must use HTTPS (plain HTTP allowed only for localhost when enabled)."
            case .unsupportedDelay:
                return "This ntfy server does not support scheduled delivery."
            case .rateLimited:
                return "Rate limited by ntfy server. Try again later."
            case .httpStatus(let code):
                return "ntfy server returned HTTP \(code)."
            case .network(let msg):
                return msg
            }
        }
    }

    static func buildRequest(
        serverURL: String,
        topic: String,
        bearerToken: String?,
        title: String,
        message: String,
        clickURL: String? = nil,
        priority: String = "default",
        sequenceID: String? = nil,
        deliverAt: Date? = nil,
        allowInsecureLocal: Bool = false
    ) -> URLRequest? {
        let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanServer.isEmpty, !cleanTopic.isEmpty,
              ScheduledPhoneReminderEngine.isAllowedServerURL(cleanServer, allowInsecureLocal: allowInsecureLocal),
              let base = URL(string: cleanServer) else {
            return nil
        }

        var endpoint = base.appendingPathComponent(cleanTopic)
        if let sequenceID, !sequenceID.isEmpty {
            endpoint = endpoint.appendingPathComponent(sequenceID)
        }

        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = Data(message.utf8)
        request.setValue("ResetRelay/0.6.0 (+https://github.com/WaqarN1596/resetrelay; macOS menu bar utility)", forHTTPHeaderField: "User-Agent")
        request.setValue(title, forHTTPHeaderField: "Title")
        request.setValue(priority, forHTTPHeaderField: "Priority")
        request.setValue("radar", forHTTPHeaderField: "Tags")
        if let sequenceID, !sequenceID.isEmpty {
            request.setValue(sequenceID, forHTTPHeaderField: "X-Sequence-ID")
        }
        if let deliverAt {
            let unix = Int(deliverAt.timeIntervalSince1970.rounded())
            request.setValue("\(unix)", forHTTPHeaderField: "X-Delay")
        }
        if let clickURL, let safe = TextSanitizer.safeExternalURL(clickURL) {
            request.setValue(safe.absoluteString, forHTTPHeaderField: "Click")
        }
        if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func buildCancelRequest(
        serverURL: String,
        topic: String,
        sequenceID: String,
        bearerToken: String?,
        allowInsecureLocal: Bool = false
    ) -> URLRequest? {
        let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanSeq = sequenceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanServer.isEmpty, !cleanTopic.isEmpty, !cleanSeq.isEmpty,
              ScheduledPhoneReminderEngine.isAllowedServerURL(cleanServer, allowInsecureLocal: allowInsecureLocal),
              let base = URL(string: cleanServer) else {
            return nil
        }

        let endpoint = base.appendingPathComponent(cleanTopic).appendingPathComponent(cleanSeq)
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "DELETE"
        request.setValue("ResetRelay/0.6.0 (+https://github.com/WaqarN1596/resetrelay; macOS menu bar utility)", forHTTPHeaderField: "User-Agent")
        if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Sends an immediate or delayed notification without ever throwing or blocking local monitoring.
    static func send(
        serverURL: String,
        topic: String,
        bearerToken: String?,
        title: String,
        message: String,
        clickURL: String? = nil,
        sequenceID: String? = nil,
        deliverAt: Date? = nil,
        allowInsecureLocal: Bool = false
    ) async -> Result<Void, Error> {
        guard let request = buildRequest(
            serverURL: serverURL,
            topic: topic,
            bearerToken: bearerToken,
            title: title,
            message: message,
            clickURL: clickURL,
            sequenceID: sequenceID,
            deliverAt: deliverAt,
            allowInsecureLocal: allowInsecureLocal
        ) else {
            return .failure(DeliveryError.invalidServerURL)
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(DeliveryError.network("Invalid response"))
            }
            if http.statusCode == 429 { return .failure(DeliveryError.rateLimited) }
            if http.statusCode == 501 || (deliverAt != nil && http.statusCode == 400) {
                return .failure(DeliveryError.unsupportedDelay)
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(DeliveryError.httpStatus(http.statusCode))
            }
            return .success(())
        } catch {
            return .failure(DeliveryError.network(error.localizedDescription))
        }
    }

    static func cancel(
        serverURL: String,
        topic: String,
        sequenceID: String,
        bearerToken: String?,
        allowInsecureLocal: Bool = false
    ) async -> Result<Void, Error> {
        guard let request = buildCancelRequest(
            serverURL: serverURL,
            topic: topic,
            sequenceID: sequenceID,
            bearerToken: bearerToken,
            allowInsecureLocal: allowInsecureLocal
        ) else {
            return .failure(DeliveryError.invalidServerURL)
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(DeliveryError.network("Invalid response"))
            }
            if http.statusCode == 404 {
                // Already deleted or dispatched on server — treat as canceled cleanly.
                return .success(())
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(DeliveryError.httpStatus(http.statusCode))
            }
            return .success(())
        } catch {
            return .failure(DeliveryError.network(error.localizedDescription))
        }
    }
}
