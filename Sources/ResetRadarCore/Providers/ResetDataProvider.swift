import Foundation

public struct ProviderFetchResult: Sendable {
    public let provider: ProviderID
    public let fetchedAt: Date
    public let forecast: ResetForecast?
    public let globalOnlyForecast: ResetForecast?
    public let events: [ResetEvent]
    public let signals: [ResetSignal]
    public let serviceStatusDescription: String?
    public let hasActiveIncident: Bool
    public let activeIncidentSummary: String?
    public let httpStatus: Int?
    public let usedCachedCopy: Bool
    public let providerReportedStale: Bool
    public let lastContentUpdatedAt: Date?
    public let schemaValid: Bool
    public let contentUnchanged: Bool
    public let fetchedFullHistory: Bool

    public init(
        provider: ProviderID,
        fetchedAt: Date = Date(),
        forecast: ResetForecast? = nil,
        globalOnlyForecast: ResetForecast? = nil,
        events: [ResetEvent] = [],
        signals: [ResetSignal] = [],
        serviceStatusDescription: String? = nil,
        hasActiveIncident: Bool = false,
        activeIncidentSummary: String? = nil,
        httpStatus: Int? = nil,
        usedCachedCopy: Bool = false,
        providerReportedStale: Bool = false,
        lastContentUpdatedAt: Date? = nil,
        schemaValid: Bool = true,
        contentUnchanged: Bool = false,
        fetchedFullHistory: Bool = false
    ) {
        self.provider = provider
        self.fetchedAt = fetchedAt
        self.forecast = forecast
        self.globalOnlyForecast = globalOnlyForecast
        self.events = events
        self.signals = signals
        self.serviceStatusDescription = serviceStatusDescription
        self.hasActiveIncident = hasActiveIncident
        self.activeIncidentSummary = activeIncidentSummary
        self.httpStatus = httpStatus
        self.usedCachedCopy = usedCachedCopy
        self.providerReportedStale = providerReportedStale
        self.lastContentUpdatedAt = lastContentUpdatedAt
        self.schemaValid = schemaValid
        self.contentUnchanged = contentUnchanged
        self.fetchedFullHistory = fetchedFullHistory
    }
}

public protocol ResetDataProvider: Sendable {
    var id: ProviderID { get }
    var capabilities: ProviderCapabilities { get }
    func fetch(using client: HTTPFetching, includeHistory: Bool, now: Date) async throws -> ProviderFetchResult
}

public extension ResetDataProvider {
    func fetch(using client: HTTPFetching, now: Date = Date()) async throws -> ProviderFetchResult {
        try await fetch(using: client, includeHistory: true, now: now)
    }
}
