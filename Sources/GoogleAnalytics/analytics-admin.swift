import Foundation
import Google
import Primitives

public enum GoogleAnalytics {}

public extension GoogleAnalytics {
    /// `accounts/{id}`: a GA4 account, which holds properties.
    struct AccountName: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([GoogleAnalytics.resourceRule(prefix: "accounts/")]).require(raw)
            self.raw = raw
        }

        public var id: String {
            String(raw.dropFirst("accounts/".count))
        }
    }

    /// `properties/{id}`: a GA4 property, what reports run against. `id` is
    /// the number the GA4 interface shows after `/p` in its URLs.
    struct PropertyName: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([GoogleAnalytics.resourceRule(prefix: "properties/")]).require(raw)
            self.raw = raw
        }

        /// A bare property id (`123456789`) or the full name.
        public init(id: String) throws(InvarianceFailure) {
            try self.init(id.hasPrefix("properties/") ? id : "properties/\(id)")
        }

        public var id: String {
            String(raw.dropFirst("properties/".count))
        }
    }

    struct PropertySummary: Sendable, Hashable {
        public let name: PropertyName
        public let displayName: String
        /// `ordinary`, `subproperty` or `rollup`.
        public let kind: String
    }

    struct AccountSummary: Sendable, Hashable {
        public let account: AccountName
        public let displayName: String
        public let properties: [PropertySummary]
    }

    /// GA4 Admin API, read-only.
    actor Admin {
        public static let base = URL(string: "https://analyticsadmin.googleapis.com/v1beta")!

        private let google: Google.Client

        public init(_ google: Google.Client) {
            self.google = google
        }

        /// Every account the login can see, with its properties.
        public func accountSummaries() async throws -> [AccountSummary] {
            try await Google.all { token in
                var query: [URLQueryItem] = [.init(name: "pageSize", value: "200")]
                if let token {
                    query.append(.init(name: "pageToken", value: token))
                }
                let response = try await self.google.send(
                    Google.Request(.get, base: Self.base, path: "/accountSummaries", query: query, scopes: [.analyticsReadonly]),
                    as: AccountSummariesResponse.self
                )
                return .init(items: try (response.accountSummaries ?? []).map { try $0.summary() }, nextPageToken: response.nextPageToken)
            }
        }
    }
}

extension GoogleAnalytics {
    static func resourceRule(prefix: String) -> InvarianceRule<String> {
        .predicate(
            where: { value in
                let id = value.dropFirst(prefix.count)
                return value.hasPrefix(prefix) && !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber }
            },
            on_failure: { _ in InvarianceViolation(ResourceNameViolation(prefix: prefix)) }
        )
    }
}

private struct ResourceNameViolation: InvarianceReason {
    let prefix: String
    var code: InvarianceCode { .custom("google.analytics.invalid_resource_name") }
    var message: String { "Expected \(prefix) followed by digits." }
}

struct AccountSummariesResponse: Decodable, Sendable {
    struct Summary: Decodable, Sendable {
        struct Property: Decodable, Sendable {
            let property: String?
            let displayName: String?
            let propertyType: String?
        }

        let account: String?
        let displayName: String?
        let propertySummaries: [Property]?

        func summary() throws -> GoogleAnalytics.AccountSummary {
            guard let account, let name = try? GoogleAnalytics.AccountName(account) else {
                throw Google.Failure.invalidResponse
            }
            return .init(
                account: name,
                displayName: displayName ?? "",
                properties: try (propertySummaries ?? []).map { property in
                    guard let raw = property.property, let name = try? GoogleAnalytics.PropertyName(raw) else {
                        throw Google.Failure.invalidResponse
                    }
                    let kind = (property.propertyType ?? "PROPERTY_TYPE_ORDINARY")
                        .replacingOccurrences(of: "PROPERTY_TYPE_", with: "")
                        .lowercased()
                    return .init(name: name, displayName: property.displayName ?? "", kind: kind)
                }
            )
        }
    }

    let accountSummaries: [Summary]?
    let nextPageToken: String?
}

public extension GoogleAnalytics {
    /// An event GA4 counts as a key event (a conversion) on a property.
    struct KeyEvent: Sendable, Hashable {
        /// `properties/{p}/keyEvents/{id}`.
        public let name: String
        public let eventName: String
        /// `once_per_event` or `once_per_session`.
        public let countingMethod: String
        /// False for events GA4 keeps marked itself (such as `purchase`).
        public let deletable: Bool
        public let custom: Bool

        public init(name: String, eventName: String, countingMethod: String, deletable: Bool, custom: Bool) {
            self.name = name
            self.eventName = eventName
            self.countingMethod = countingMethod
            self.deletable = deletable
            self.custom = custom
        }
    }

    /// What `set` would change: events to mark and key events to unmark.
    struct KeyEventPlan: Sendable, Hashable {
        public let mark: [String]
        public let unmark: [KeyEvent]
        /// Wanted unmarked, but GA4 does not allow it.
        public let locked: [KeyEvent]
        public let unchanged: [String]

        public var isEmpty: Bool {
            mark.isEmpty && unmark.isEmpty
        }

        public init(current: [KeyEvent], wanted: Set<String>) {
            let marked = Set(current.map(\.eventName))
            mark = wanted.subtracting(marked).sorted()
            let extra = current.filter { !wanted.contains($0.eventName) }
            unmark = extra.filter(\.deletable).sorted { $0.eventName < $1.eventName }
            locked = extra.filter { !$0.deletable }.sorted { $0.eventName < $1.eventName }
            unchanged = wanted.intersection(marked).sorted()
        }
    }
}

public extension GoogleAnalytics.Admin {
    func keyEvents(of property: GoogleAnalytics.PropertyName) async throws -> [GoogleAnalytics.KeyEvent] {
        try await Google.all { token in
            var query: [URLQueryItem] = [.init(name: "pageSize", value: "200")]
            if let token {
                query.append(.init(name: "pageToken", value: token))
            }
            let response = try await self.send(
                Google.Request(.get, base: Self.base, path: "/\(property.raw)/keyEvents", query: query, scopes: [.analyticsReadonly]),
                as: KeyEventsResponse.self
            )
            return .init(items: (response.keyEvents ?? []).compactMap { $0.keyEvent() }, nextPageToken: response.nextPageToken)
        }
    }

    /// Marks `eventName` as a key event, counted once per event.
    @discardableResult
    func markKeyEvent(_ eventName: String, on property: GoogleAnalytics.PropertyName) async throws -> GoogleAnalytics.KeyEvent {
        let body = try JSONEncoder().encode(["eventName": eventName, "countingMethod": "ONCE_PER_EVENT"])
        let created = try await send(
            Google.Request(.post, base: Self.base, path: "/\(property.raw)/keyEvents", body: body, scopes: [.analyticsEdit]),
            as: KeyEventsResponse.KeyEvent.self
        )
        guard let event = created.keyEvent() else {
            throw Google.Failure.invalidResponse
        }
        return event
    }

    func unmarkKeyEvent(_ event: GoogleAnalytics.KeyEvent) async throws {
        guard event.name.hasPrefix("properties/"), !event.name.contains("..") else {
            throw Google.Failure.invalidResponse
        }
        try await sendRaw(Google.Request(.delete, base: Self.base, path: "/\(event.name)", scopes: [.analyticsEdit]))
    }
}

extension GoogleAnalytics.Admin {
    func send<T: Decodable & Sendable>(_ request: Google.Request, as type: T.Type) async throws -> T {
        try await google.send(request, as: type)
    }

    func sendRaw(_ request: Google.Request) async throws {
        try await google.send(request)
    }
}

struct KeyEventsResponse: Decodable, Sendable {
    struct KeyEvent: Decodable, Sendable {
        let name: String?
        let eventName: String?
        let countingMethod: String?
        let deletable: Bool?
        let custom: Bool?

        func keyEvent() -> GoogleAnalytics.KeyEvent? {
            guard let name, let eventName else { return nil }
            return .init(
                name: name,
                eventName: eventName,
                countingMethod: (countingMethod ?? "ONCE_PER_EVENT").lowercased(),
                deletable: deletable ?? true,
                custom: custom ?? false
            )
        }
    }

    let keyEvents: [KeyEvent]?
    let nextPageToken: String?
}

public extension GoogleAnalytics {
    /// A web data stream of a property (the `G-…` measurement id).
    struct WebStream: Sendable, Hashable {
        /// `properties/{p}/dataStreams/{s}`.
        public let name: String
        public let displayName: String
        public let measurementID: String?
        public let defaultURI: String?
    }

    /// What GA4 collects on its own for a web stream. Only the switches read here.
    struct EnhancedMeasurement: Sendable, Hashable, Codable {
        public var streamEnabled: Bool?
        public var scrollsEnabled: Bool?
        public var outboundClicksEnabled: Bool?
        public var siteSearchEnabled: Bool?
        public var videoEngagementEnabled: Bool?
        public var fileDownloadsEnabled: Bool?
        public var pageChangesEnabled: Bool?
        public var formInteractionsEnabled: Bool?
    }
}

public extension GoogleAnalytics.Admin {
    static let alphaBase = URL(string: "https://analyticsadmin.googleapis.com/v1alpha")!

    func webStreams(of property: GoogleAnalytics.PropertyName) async throws -> [GoogleAnalytics.WebStream] {
        let response = try await send(
            Google.Request(.get, base: Self.base, path: "/\(property.raw)/dataStreams", scopes: [.analyticsReadonly]),
            as: DataStreamsResponse.self
        )
        return (response.dataStreams ?? []).compactMap { stream in
            guard stream.type == "WEB_DATA_STREAM", let name = stream.name, Self.isStreamName(name) else { return nil }
            return .init(
                name: name,
                displayName: stream.displayName ?? "",
                measurementID: stream.webStreamData?.measurementId,
                defaultURI: stream.webStreamData?.defaultUri
            )
        }
    }

    func enhancedMeasurement(of stream: GoogleAnalytics.WebStream) async throws -> GoogleAnalytics.EnhancedMeasurement {
        guard Self.isStreamName(stream.name) else { throw Google.Failure.invalidResponse }
        return try await send(
            Google.Request(.get, base: Self.alphaBase, path: "/\(stream.name)/enhancedMeasurementSettings", scopes: [.analyticsReadonly]),
            as: GoogleAnalytics.EnhancedMeasurement.self
        )
    }

    /// Turns automatic form tracking (form_start / form_submit) on or off.
    @discardableResult
    func setFormInteractions(_ enabled: Bool, on stream: GoogleAnalytics.WebStream) async throws -> GoogleAnalytics.EnhancedMeasurement {
        guard Self.isStreamName(stream.name) else { throw Google.Failure.invalidResponse }
        return try await send(
            Google.Request(
                .patch,
                base: Self.alphaBase,
                path: "/\(stream.name)/enhancedMeasurementSettings",
                query: [.init(name: "updateMask", value: "formInteractionsEnabled")],
                body: try JSONEncoder().encode(["formInteractionsEnabled": enabled]),
                scopes: [.analyticsEdit]
            ),
            as: GoogleAnalytics.EnhancedMeasurement.self
        )
    }

    static func isStreamName(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "properties" && parts[2] == "dataStreams"
            && [parts[1], parts[3]].allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}

struct DataStreamsResponse: Decodable, Sendable {
    struct Stream: Decodable, Sendable {
        struct Web: Decodable, Sendable {
            let measurementId: String?
            let defaultUri: String?
        }

        let name: String?
        let type: String?
        let displayName: String?
        let webStreamData: Web?
    }

    let dataStreams: [Stream]?
}
