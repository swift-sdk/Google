import Foundation
import Google

public enum GoogleSearchConsole {}

public extension GoogleSearchConsole {
    /// A Search Console property: `https://example.com/` or `sc-domain:example.com`.
    struct Site: Sendable, Hashable {
        public let url: String
        /// `siteOwner`, `siteFullUser`, `siteRestrictedUser`, `siteUnverifiedUser`.
        public let permission: String
    }

    /// The fields Search Analytics groups by.
    enum Dimension: String, CaseIterable, Sendable, Hashable {
        case query, page, date, country, device, searchAppearance
    }

    struct Query: Sendable, Hashable {
        public var from: Google.Day
        public var to: Google.Day
        public var dimensions: [Dimension]
        /// At most this many rows; Google returns the largest by clicks first.
        public var limit: Int
        /// `web`, `image`, `video`, `news`, `discover`, `googleNews`.
        public var type: String

        public init(from: Google.Day, to: Google.Day, dimensions: [Dimension], limit: Int = 1_000, type: String = "web") {
            self.from = from
            self.to = to
            self.dimensions = dimensions
            self.limit = limit
            self.type = type
        }
    }

    struct Row: Sendable, Hashable {
        /// One value per dimension, in the query's order.
        public let keys: [String]
        public let clicks: Int
        public let impressions: Int
        public let ctr: Double
        /// Average position, 1 being the top.
        public let position: Double

        public init(keys: [String], clicks: Int, impressions: Int, ctr: Double, position: Double) {
            self.keys = keys
            self.clicks = clicks
            self.impressions = impressions
            self.ctr = ctr
            self.position = position
        }
    }

    /// Search Console (Webmasters v3), read-only.
    actor Client {
        public static let base = URL(string: "https://www.googleapis.com/webmasters/v3")!
        /// Google's maximum rows per request.
        public static let pageSize = 25_000

        private let google: Google.Client

        public init(_ google: Google.Client) {
            self.google = google
        }

        public func sites() async throws -> [Site] {
            let data = try await google.send(Google.Request(.get, base: Self.base, path: "/sites", scopes: [.webmastersReadonly]))
            let body = try JSONDecoder().decode(Google.JSON.self, from: data)
            return (body["siteEntry"]?.array ?? []).compactMap { entry in
                entry["siteUrl"]?.string.map { Site(url: $0, permission: entry["permissionLevel"]?.string ?? "") }
            }
        }

        public func query(_ query: Query, site: String) async throws -> [Row] {
            var rows: [Row] = []
            while rows.count < query.limit {
                let size = min(Self.pageSize, query.limit - rows.count)
                let body: Google.JSON = .object([
                    "startDate": .string(query.from.raw),
                    "endDate": .string(query.to.raw),
                    "dimensions": .array(query.dimensions.map { .string($0.rawValue) }),
                    "type": .string(query.type),
                    "rowLimit": .number(Double(size)),
                    "startRow": .number(Double(rows.count)),
                ])
                let data = try await google.send(
                    Google.Request(
                        .post,
                        base: Self.base,
                        path: "/sites/\(Self.encode(site))/searchAnalytics/query",
                        body: try JSONEncoder().encode(body),
                        scopes: [.webmastersReadonly],
                        idempotent: true
                    )
                )
                let page = try GoogleSearchConsole.decodeRows(data)
                rows += page
                if page.count < size {
                    break
                }
            }
            return rows
        }

        /// The site goes in the path whole, `:` and `/` included.
        static func encode(_ site: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            return site.addingPercentEncoding(withAllowedCharacters: allowed) ?? site
        }
    }
}

extension GoogleSearchConsole {
    @_spi(Testing) public static func decodeRows(_ data: Data) throws -> [Row] {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        return try (body["rows"]?.array ?? []).map { row in
            guard case .number(let clicks)? = row["clicks"], case .number(let impressions)? = row["impressions"] else {
                throw Google.Failure.invalidResponse
            }
            var ctr = 0.0, position = 0.0
            if case .number(let value)? = row["ctr"] { ctr = value }
            if case .number(let value)? = row["position"] { position = value }
            return Row(
                keys: (row["keys"]?.array ?? []).compactMap(\.string),
                clicks: Int(clicks),
                impressions: Int(impressions),
                ctr: ctr,
                position: position
            )
        }
    }
}
