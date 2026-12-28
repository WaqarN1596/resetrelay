import Foundation
import ResetRadarCore

/// Lightweight, zero-backend, fire-and-forget iPhone notification delivery via ntfy.
/// Uses a single HTTP POST on meaningful events — no polling or persistent connections.
enum PhoneNotificationSender {
    static func buildRequest(
        serverURL: String,
        topic: String,
        bearerToken: String?,
        title: String,
        message: String,
        clickURL: String? = nil,
        priority: String = "default"
    ) -> URLRequest? {
        let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanServer.isEmpty, !cleanTopic.isEmpty,
              let base = URL(string: cleanServer),
              let scheme = base.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        let endpoint = base.appendingPathComponent(cleanTopic)
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = Data(message.utf8)
        request.setValue("ResetRelay/0.1.0 (+https://github.com/WaqarN1596/resetrelay; macOS menu bar utility)", forHTTPHeaderField: "User-Agent")
        request.setValue(title, forHTTPHeaderField: "Title")
        request.setValue(priority, forHTTPHeaderField: "Priority")
        request.setValue("radar", forHTTPHeaderField: "Tags")
        if let clickURL, let safe = TextSanitizer.safeExternalURL(clickURL) {
            request.setValue(safe.absoluteString, forHTTPHeaderField: "Click")
        }
        if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Sends a push notification without ever throwing or blocking local monitoring.
    static func send(
        serverURL: String,
        topic: String,
        bearerToken: String?,
        title: String,
        message: String,
        clickURL: String? = nil
    ) async -> Result<Void, Error> {
        guard let request = buildRequest(
            serverURL: serverURL,
            topic: topic,
            bearerToken: bearerToken,
            title: title,
            message: message,
            clickURL: clickURL
        ) else {
            return .failure(HTTPClientError.invalidResponse)
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(HTTPClientError.invalidResponse)
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(HTTPClientError.httpStatus(http.statusCode, retryAfter: nil))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
