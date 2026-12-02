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
