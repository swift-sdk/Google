import Foundation
import Google

public enum GoogleTagManager {}

public extension GoogleTagManager {
    /// A tag, trigger or variable setting: a value, a list or a map of further parameters.
    indirect enum Parameter: Sendable, Hashable, Decodable {
        case value(key: String?, type: String, value: String)
        case list(key: String?, items: [Parameter])
        case map(key: String?, entries: [Parameter])

        private enum CodingKeys: String, CodingKey {
            case type, key, value, list, map
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decodeIfPresent(String.self, forKey: .type) ?? "template"
            let key = try container.decodeIfPresent(String.self, forKey: .key)
            switch type {
            case "list":
                self = .list(key: key, items: try container.decodeIfPresent([Parameter].self, forKey: .list) ?? [])
            case "map":
                self = .map(key: key, entries: try container.decodeIfPresent([Parameter].self, forKey: .map) ?? [])
            default:
                self = .value(key: key, type: type, value: try container.decodeIfPresent(String.self, forKey: .value) ?? "")
            }
        }

        public var key: String? {
            switch self {
            case .value(let key, _, _), .list(let key, _), .map(let key, _): key
            }
        }

        /// One line: `value`, `[a, b]`, `{k: v, …}`.
        public var summary: String {
            switch self {
            case .value(_, _, let value):
                return value
            case .list(_, let items):
                return "[" + items.map(\.summary).joined(separator: ", ") + "]"
            case .map(_, let entries):
                return "{" + entries.map { "\($0.key ?? "?"): \($0.summary)" }.joined(separator: ", ") + "}"
            }
        }
    }

    /// A trigger condition: `{{Click URL}} contains tel:`.
    struct Condition: Sendable, Hashable, Decodable {
        public let type: String
        public let parameter: [Parameter]?

        public var summary: String {
            let values = (parameter ?? []).filter { $0.key == "arg0" || $0.key == "arg1" }.map(\.summary)
            let negate = (parameter ?? []).contains { $0.key == "negate" && $0.summary == "true" }
            return (values.first ?? "?") + (negate ? " not " : " ") + type + " " + (values.dropFirst().first ?? "")
        }
    }

    struct Tag: Sendable, Hashable, Decodable {
        public let tagId: String?
        public let name: String
        public let type: String
        public let parameter: [Parameter]?
        public let firingTriggerId: [String]?
        public let blockingTriggerId: [String]?
        public let paused: Bool?
    }

    struct Trigger: Sendable, Hashable, Decodable {
        public let triggerId: String
        public let name: String
        public let type: String
        public let customEventFilter: [Condition]?
        public let filter: [Condition]?
        public let autoEventFilter: [Condition]?
    }

    struct Variable: Sendable, Hashable, Decodable {
        public let name: String
        public let type: String
        public let parameter: [Parameter]?
    }

    struct Container: Sendable, Hashable, Decodable {
        /// `accounts/{a}/containers/{c}`.
        public let path: String
        public let publicId: String
        public let name: String
    }

    /// The published version of a container.
    struct LiveVersion: Sendable, Hashable, Decodable {
        public let containerVersionId: String?
        public let name: String?
        public let tag: [Tag]?
        public let trigger: [Trigger]?
        public let variable: [Variable]?
    }

    /// Tag Manager API v2, read-only.
    actor Client {
        public static let base = URL(string: "https://tagmanager.googleapis.com/tagmanager/v2")!

        private let google: Google.Client

        public init(_ google: Google.Client) {
            self.google = google
        }

        public func containers() async throws -> [Container] {
            var result: [Container] = []
            let accounts = try await google.send(
                Google.Request(.get, base: Self.base, path: "/accounts", scopes: [.tagManagerReadonly]),
                as: AccountsResponse.self
            )
            for account in accounts.account ?? [] {
                guard let path = account.path, path.hasPrefix("accounts/"), !path.contains("..") else { continue }
                let containers = try await google.send(
                    Google.Request(.get, base: Self.base, path: "/\(path)/containers", scopes: [.tagManagerReadonly]),
                    as: ContainersResponse.self
                )
                result += containers.container ?? []
            }
            return result
        }

        /// The container with public id `GTM-…`, or nil when this login cannot see it.
        public func container(publicID: String) async throws -> Container? {
            try await containers().first { $0.publicId == publicID }
        }

        public func liveVersion(of container: Container) async throws -> LiveVersion {
            guard container.path.hasPrefix("accounts/"), !container.path.contains("..") else {
                throw Google.Failure.invalidResponse
            }
            return try await google.send(
                Google.Request(.get, base: Self.base, path: "/\(container.path)/versions:live", scopes: [.tagManagerReadonly]),
                as: LiveVersion.self
            )
        }
    }
}

struct AccountsResponse: Decodable, Sendable {
    struct Account: Decodable, Sendable {
        let path: String?
    }

    let account: [Account]?
}

struct ContainersResponse: Decodable, Sendable {
    let container: [GoogleTagManager.Container]?
}
