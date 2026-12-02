import Foundation

public extension Google {
    /// Any JSON value: for responses read and written back whole, so fields
    /// the SDK does not model survive an edit (Tag Manager tags, Ads rows).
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

        public var bool: Bool? {
            if case .bool(let value) = self { return value }
            return nil
        }

        public var array: [JSON]? {
            if case .array(let value) = self { return value }
            return nil
        }

    }

}
