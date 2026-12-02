import Foundation
import Google
import HTTP

public extension GoogleTagManager {
    /// Any JSON value. Tags and triggers are read and written back whole, so
    /// fields this SDK does not model survive an edit.
    indirect enum JSON: Sendable, Hashable, Codable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([JSON])
        case object([String: JSON])

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else if let value = try? container.decode([JSON].self) {
                self = .array(value)
            } else {
                self = .object(try container.decode([String: JSON].self))
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case .bool(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            }
        }

        public subscript(key: String) -> JSON? {
            get {
                if case .object(let object) = self { return object[key] }
                return nil
            }
            set {
                guard case .object(var object) = self else { return }
                object[key] = newValue
                self = .object(object)
            }
        }

        public var string: String? {
            if case .string(let value) = self { return value }
            return nil
        }

        public var array: [JSON]? {
            if case .array(let value) = self { return value }
            return nil
        }

        /// A template parameter: `{"type": "template", "key": key, "value": value}`.
        public static func parameter(_ key: String, _ value: String, type: String = "template") -> JSON {
            .object(["type": .string(type), "key": .string(key), "value": .string(value)])
        }
    }

    /// A trigger condition as the API writes it.
    static func condition(_ type: String, _ left: String, _ right: String, negate: Bool = false) -> JSON {
        var parameters: [JSON] = [.parameter("arg0", left), .parameter("arg1", right)]
        if negate {
            parameters.append(.parameter("negate", "true", type: "boolean"))
        }
        return .object(["type": .string(type), "parameter": .array(parameters)])
    }
}

public extension GoogleTagManager.Client {
    /// A new workspace, so edits never mix with anything left unsaved in the
    /// Default Workspace. Creating a version from it consumes it.
    func createWorkspace(in container: GoogleTagManager.Container, name: String) async throws -> String {
        let created = try await write(.post, "/\(container.path)/workspaces", body: .object(["name": .string(name)]))
        guard let path = created["path"]?.string, Self.isPath(path) else {
            throw Google.Failure.invalidResponse
        }
        return path
    }

    func workspaceTags(_ workspace: String) async throws -> [GoogleTagManager.JSON] {
        try await read("/\(workspace)/tags")["tag"]?.array ?? []
    }

    func workspaceTriggers(_ workspace: String) async throws -> [GoogleTagManager.JSON] {
        try await read("/\(workspace)/triggers")["trigger"]?.array ?? []
    }

    @discardableResult
    func createTrigger(_ trigger: GoogleTagManager.JSON, in workspace: String) async throws -> GoogleTagManager.JSON {
        try await write(.post, "/\(workspace)/triggers", body: trigger)
    }

    @discardableResult
    func updateTag(_ tag: GoogleTagManager.JSON) async throws -> GoogleTagManager.JSON {
        guard let path = tag["path"]?.string, Self.isPath(path) else {
            throw Google.Failure.invalidResponse
        }
        return try await write(.put, "/\(path)", body: tag)
    }

    /// Enables a built-in variable such as `pageHostname`; already enabled is fine.
    func enableBuiltInVariable(_ type: String, in workspace: String) async throws {
        do {
            _ = try await write(.post, "/\(workspace)/built_in_variables", query: [.init(name: "type", value: type)], body: nil)
        } catch Google.Failure.api(let status, _, _, _) where status == 400 || status == 409 {
            // Already enabled.
        }
    }

    /// Turns the workspace into a new, unpublished container version.
    func createVersion(from workspace: String, name: String, notes: String) async throws -> (id: String, path: String) {
        let response = try await write(
            .post,
            "/\(workspace):create_version",
            body: .object(["name": .string(name), "notes": .string(notes)])
        )
        guard let version = response["containerVersion"],
              let id = version["containerVersionId"]?.string,
              let path = version["path"]?.string, Self.isPath(path)
        else {
            if let error = response["compilerError"], error != .bool(false) {
                throw Google.Failure.failedPrecondition(reason: "the workspace does not compile")
            }
            throw Google.Failure.invalidResponse
        }
        return (id, path)
    }

    /// Publishes `accounts/{a}/containers/{c}/versions/{v}`: it goes live on the site.
    func publish(versionPath: String) async throws {
        guard Self.isPath(versionPath), versionPath.contains("/versions/") else {
            throw Google.Failure.invalidResponse
        }
        _ = try await write(.post, "/\(versionPath):publish", body: nil, scopes: [.tagManagerPublish])
    }

    private func read(_ path: String) async throws -> GoogleTagManager.JSON {
        try await google.send(
            Google.Request(.get, base: Self.base, path: path, scopes: [.tagManagerEditContainers]),
            as: GoogleTagManager.JSON.self
        )
    }

    private func write(
        _ method: HTTPMethod,
        _ path: String,
        query: [URLQueryItem] = [],
        body: GoogleTagManager.JSON?,
        scopes: Set<Google.Scope>? = nil
    ) async throws -> GoogleTagManager.JSON {
        let needed = scopes ?? (path.hasSuffix(":create_version") ? [.tagManagerEditVersions] : [.tagManagerEditContainers])
        let data = try await google.send(
            Google.Request(
                method,
                base: Self.base,
                path: path,
                query: query,
                body: try body.map { try JSONEncoder().encode($0) },
                scopes: needed
            )
        )
        if data.isEmpty {
            return .object([:])
        }
        return try JSONDecoder().decode(GoogleTagManager.JSON.self, from: data)
    }

    static func isPath(_ path: String) -> Bool {
        path.hasPrefix("accounts/") && !path.contains("..") && !path.contains("//")
    }
}
