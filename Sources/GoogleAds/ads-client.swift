import Foundation
import Google
import Primitives

public enum GoogleAds {}

public extension GoogleAds {
    typealias Row = Google.JSON

    /// A Google Ads customer id: ten digits, written `123-456-7890` in the interface.
    struct CustomerID: CodableInvariant, Sendable, Hashable, CustomStringConvertible {
        public let raw: String

        /// Accepts `1234567890`, `123-456-7890` and `customers/1234567890`.
        public init(_ raw: String) throws(InvarianceFailure) {
            let digits = raw.replacingOccurrences(of: "customers/", with: "").replacingOccurrences(of: "-", with: "")
            try Invariance([
                .predicate(
                    where: { $0.count == 10 && $0.allSatisfy { $0.isASCII && $0.isNumber } },
                    on_failure: { _ in InvarianceViolation(CustomerIDViolation()) }
                ),
            ]).require(digits)
            self.raw = digits
        }

        /// `123-456-7890`.
        public var description: String {
            let chars = Array(raw)
            return String(chars[0..<3]) + "-" + String(chars[3..<6]) + "-" + String(chars[6..<10])
        }

        public var resourceName: String {
            "customers/\(raw)"
        }
    }

    struct Customer: Sendable, Hashable {
        public let id: CustomerID
        public let name: String
        public let isManager: Bool
        public let currency: String?
        public let timeZone: String?
        public let isTest: Bool
    }

    /// A manager's link to a client, seen from the client.
    struct ManagerLink: Sendable, Hashable {
        /// `customers/{client}/customerManagerLinks/{manager}~{link}`.
        public let resourceName: String
        public let manager: CustomerID
        /// `ACTIVE`, `PENDING`, `REFUSED`, `CANCELED`, `INACTIVE`.
        public let status: String
    }

    /// Google Ads API over REST. The version is the newest that answers, found once.
    actor Client {
        public static let host = URL(string: "https://googleads.googleapis.com")!
        /// Newest first. Google ships several versions a year and retires each after about a year.
        public static let candidateVersions = Array((19...32).reversed())

        private let google: Google.Client
        private var version: Int?

        public init(_ google: Google.Client, version: Int? = nil) {
            self.google = google
            self.version = version
        }

        /// The API version in use (`v22`); probes on first use.
        public func apiVersion() async throws -> Int {
            if let version {
                return version
            }
            for candidate in Self.candidateVersions {
                do {
                    _ = try await google.send(
                        Google.Request(.get, base: Self.base(candidate), path: "/customers:listAccessibleCustomers", scopes: [.adwords]),
                        as: AccessibleResponse.self
                    )
                    version = candidate
                    return candidate
                } catch Google.Failure.notFound {
                    continue
                } catch Google.Failure.api(let status, _, _, _) where status == 404 || status == 501 {
                    continue
                }
            }
            throw Google.Failure.notFound
        }

        /// Customers the login can reach directly (not through a manager).
        public func accessibleCustomers() async throws -> [CustomerID] {
            let response = try await google.send(
                Google.Request(.get, base: try await base(), path: "/customers:listAccessibleCustomers", scopes: [.adwords]),
                as: AccessibleResponse.self
            )
            return (response.resourceNames ?? []).compactMap { try? CustomerID($0) }
        }

        public func customer(_ id: CustomerID) async throws -> Customer {
            let rows = try await search(
                "SELECT customer.id, customer.descriptive_name, customer.manager, customer.currency_code, customer.time_zone, customer.test_account FROM customer",
                in: id
            )
            guard let customer = rows.first?["customer"] else {
                throw Google.Failure.invalidResponse
            }
            return Customer(
                id: id,
                name: customer["descriptiveName"]?.string ?? "",
                isManager: customer["manager"]?.bool ?? false,
                currency: customer["currencyCode"]?.string,
                timeZone: customer["timeZone"]?.string,
                isTest: customer["testAccount"]?.bool ?? false
            )
        }

        public func managerLinks(of client: CustomerID) async throws -> [ManagerLink] {
            try await search(
                "SELECT customer_manager_link.resource_name, customer_manager_link.manager_customer, customer_manager_link.status FROM customer_manager_link",
                in: client
            ).compactMap { row in
                guard let link = row["customerManagerLink"],
                      let name = link["resourceName"]?.string,
                      let manager = link["managerCustomer"]?.string.flatMap({ try? CustomerID($0) })
                else { return nil }
                return ManagerLink(resourceName: name, manager: manager, status: link["status"]?.string ?? "")
            }
        }

        /// The manager invites the client (status PENDING until the client accepts).
        public func invite(_ client: CustomerID, from manager: CustomerID) async throws {
            let body: Row = .object(["operation": .object(["create": .object([
                "clientCustomer": .string(client.resourceName),
                "status": .string("PENDING"),
            ])])])
            _ = try await mutate("/\(manager.resourceName)/customerClientLinks:mutate", body: body, login: manager)
        }

        /// The client accepts a pending invitation.
        public func accept(_ link: ManagerLink, as client: CustomerID) async throws {
            guard link.resourceName.hasPrefix("\(client.resourceName)/customerManagerLinks/") else {
                throw Google.Failure.invalidResponse
            }
            let body: Row = .object(["operations": .array([.object([
                "update": .object(["resourceName": .string(link.resourceName), "status": .string("ACTIVE")]),
                "updateMask": .string("status"),
            ])])])
            _ = try await mutate("/\(client.resourceName)/customerManagerLinks:mutate", body: body, login: client)
        }

        /// Every row of a GAQL query, as JSON objects keyed like the API (`campaign`, `metrics`, …).
        public func search(_ query: String, in customer: CustomerID, login: CustomerID? = nil) async throws -> [Row] {
            var rows: [Row] = []
            var token: String?
            repeat {
                var body: [String: Row] = ["query": .string(query)]
                if let token {
                    body["pageToken"] = .string(token)
                }
                let page = try await send("/\(customer.resourceName)/googleAds:search", body: .object(body), login: login, idempotent: true)
                rows += page["results"]?.array ?? []
                token = page["nextPageToken"]?.string
            } while token != nil
            return rows
        }

        /// Updates one resource through its service (`conversionActions`, `campaigns`, …):
        /// only the fields in `update`, named in the update mask.
        @discardableResult
        public func update(_ service: String, resourceName: String, fields: [String: Row], mask: String? = nil, in customer: CustomerID) async throws -> Row {
            guard service.allSatisfy(\.isLetter),
                  resourceName.hasPrefix("\(customer.resourceName)/\(service)/"),
                  !resourceName.contains("..")
            else {
                throw Google.Failure.invalidResponse
            }
            var update = fields
            update["resourceName"] = .string(resourceName)
            // Nested fields need an explicit mask (`networkSettings.targetContentNetwork`).
            let mask = mask ?? fields.keys.sorted().joined(separator: ",")
            let body: Row = .object(["operations": .array([.object([
                "update": .object(update),
                "updateMask": .string(mask),
            ])])])
            return try await mutate("/\(customer.resourceName)/\(service):mutate", body: body, login: customer)
        }

        /// Removes one resource through its service; the API's only way to remove
        /// (setting a REMOVED status is refused).
        public func remove(_ service: String, resourceName: String, in customer: CustomerID) async throws {
            guard service.allSatisfy(\.isLetter),
                  resourceName.hasPrefix("\(customer.resourceName)/\(service)/"),
                  !resourceName.contains("..")
            else {
                throw Google.Failure.invalidResponse
            }
            let body: Row = .object(["operations": .array([.object(["remove": .string(resourceName)])])])
            _ = try await mutate("/\(customer.resourceName)/\(service):mutate", body: body, login: customer)
        }

        /// Creates resources through a service and returns their resource names, in order.
        public func create(_ service: String, _ objects: [Row], in customer: CustomerID) async throws -> [String] {
            guard service.allSatisfy(\.isLetter), !objects.isEmpty else {
                throw Google.Failure.invalidResponse
            }
            let body: Row = .object(["operations": .array(objects.map { .object(["create": $0]) })])
            let response = try await mutate("/\(customer.resourceName)/\(service):mutate", body: body, login: customer)
            return (response["results"]?.array ?? []).compactMap { $0["resourceName"]?.string }
        }

        /// Adds negative keywords to a campaign (phrase match: blocks any search containing the phrase).
        public func addNegativeKeywords(_ phrases: [String], toCampaign campaign: String, in customer: CustomerID) async throws {
            guard campaign.hasPrefix("\(customer.resourceName)/campaigns/"), !campaign.contains("..") else {
                throw Google.Failure.invalidResponse
            }
            let operations: [Row] = phrases.map { phrase in
                .object(["create": .object([
                    "campaign": .string(campaign),
                    "negative": .bool(true),
                    "keyword": .object(["text": .string(phrase), "matchType": .string("PHRASE")]),
                ])])
            }
            _ = try await mutate("/\(customer.resourceName)/campaignCriteria:mutate", body: .object(["operations": .array(operations)]), login: customer)
        }

        /// Keyword Planner's search volumes for exact keywords: the average and each of the
        /// last twelve months, for one language and the given locations (`geoTargetConstants/20766`).
        public func keywordHistoricalMetrics(_ keywords: [String], locations: [String], language: String, in customer: CustomerID) async throws -> [Row] {
            guard !keywords.isEmpty else {
                return []
            }
            let body: Row = .object([
                "keywords": .array(keywords.map { .string($0) }),
                "geoTargetConstants": .array(locations.map { .string($0) }),
                "language": .string(language),
                "keywordPlanNetwork": .string("GOOGLE_SEARCH"),
                "includeAdultKeywords": .bool(false),
            ])
            // A read, though sent as POST.
            let response = try await send("/\(customer.resourceName):generateKeywordHistoricalMetrics", body: body, login: customer, idempotent: true)
            return response["results"]?.array ?? []
        }

        private func mutate(_ path: String, body: Row, login: CustomerID) async throws -> Row {
            try await send(path, body: body, login: login, idempotent: false)
        }

        private func send(_ path: String, body: Row, login: CustomerID?, idempotent: Bool) async throws -> Row {
            var request = try Google.Request(
                .post,
                base: try await base(),
                path: path,
                body: try JSONEncoder().encode(body),
                scopes: [.adwords],
                idempotent: idempotent
            )
            if let login {
                request.headers["login-customer-id"] = login.raw
            }
            let data = try await google.send(request)
            return try JSONDecoder().decode(Row.self, from: data)
        }

        private func base() async throws -> URL {
            Self.base(try await apiVersion())
        }

        private static func base(_ version: Int) -> URL {
            host.appendingPathComponent("v\(version)")
        }
    }

}

private struct CustomerIDViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.ads.invalid_customer_id") }
    var message: String { "Expected a ten-digit Google Ads customer id, e.g. 123-456-7890." }
}

struct AccessibleResponse: Decodable, Sendable {
    let resourceNames: [String]?
}
