import Foundation
import Google
import Primitives

public extension GoogleBusinessProfile {
    /// A change to the profile's description and services, and nothing else.
    ///
    /// Name, address, categories, service area and hours are not part of
    /// this type, so an edit cannot touch the fields Google re-verifies on
    /// (an address added to a service-area business sends it into
    /// verification). The update mask is built from the fields present.
    struct ProfileEdit: Sendable, Hashable, Decodable {
        public enum Service: Sendable, Hashable {
            /// One of Google's services for the category
            /// (`job_type_id:dog_training`), with our own description.
            case predefined(id: String, description: String?)
            /// A service with its own name.
            case own(name: String, description: String?)

            public var description: String? {
                switch self {
                case .predefined(_, let description), .own(_, let description): description
                }
            }
        }

        /// Google's limits: description 750, a service's name 140 and its
        /// description 300 characters.
        public static let descriptionLimit = 750
        public static let serviceNameLimit = 140
        public static let serviceDescriptionLimit = 300

        public let description: String?
        /// The full list: it replaces every service on the profile.
        public let services: [Service]?

        public init(description: String? = nil, services: [Service]? = nil) throws(InvarianceFailure) {
            let text = description?.trimmingCharacters(in: .whitespacesAndNewlines)
            try Invariance([
                .predicate(
                    where: { (edit: (String?, [Service]?)) in
                        let (text, services) = edit
                        guard text != nil || services != nil else { return false }
                        if let text {
                            guard !text.isEmpty, text.count <= Self.descriptionLimit else { return false }
                            let lowered = text.lowercased()
                            guard !lowered.contains("http://"), !lowered.contains("https://"), !lowered.contains("www.") else { return false }
                        }
                        if let services {
                            var names = Set<String>()
                            for service in services {
                                switch service {
                                case .predefined(let id, _):
                                    guard id.hasPrefix("job_type_id:"), names.insert(id).inserted else { return false }
                                case .own(let name, _):
                                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                                    guard !trimmed.isEmpty, trimmed.count <= Self.serviceNameLimit,
                                          names.insert(trimmed.lowercased()).inserted else { return false }
                                }
                                if let description = service.description, description.count > Self.serviceDescriptionLimit {
                                    return false
                                }
                            }
                        }
                        return true
                    },
                    on_failure: { _ in InvarianceViolation(ProfileEditViolation()) }
                ),
            ]).require((text, services))
            self.description = text
            self.services = services
        }

        /// `{"description": "…", "services": [{"predefined": "job_type_id:…", "description": "…"}, {"name": "…", "description": "…"}]}`
        public init(from decoder: any Decoder) throws {
            struct Raw: Decodable {
                struct Service: Decodable {
                    let predefined: String?
                    let name: String?
                    let description: String?
                }
                let description: String?
                let services: [Service]?
            }
            let raw = try Raw(from: decoder)
            let services = try raw.services?.map { service -> Service in
                switch (service.predefined, service.name) {
                case (let id?, nil): return .predefined(id: id, description: service.description)
                case (nil, let name?): return .own(name: name, description: service.description)
                default:
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A service has either predefined or name."))
                }
            }
            try self.init(description: raw.description, services: services)
        }

        /// The fields this edit changes, as Google's update mask.
        public var updateMask: String {
            [description.map { _ in "profile.description" }, services.map { _ in "serviceItems" }]
                .compactMap { $0 }
                .joined(separator: ",")
        }

        /// The request body; own services need the category they sit under.
        func body(category: String) -> Google.JSON {
            var location: [String: Google.JSON] = [:]
            if let description {
                location["profile"] = .object(["description": .string(description)])
            }
            if let services {
                let categoryName = category.hasPrefix("categories/") ? category : "categories/\(category)"
                location["serviceItems"] = .array(services.map { service in
                    switch service {
                    case .predefined(let id, let description):
                        var item: [String: Google.JSON] = ["serviceTypeId": .string(id)]
                        if let description { item["description"] = .string(description) }
                        return .object(["structuredServiceItem": .object(item)])
                    case .own(let name, let description):
                        var label: [String: Google.JSON] = ["displayName": .string(name), "languageCode": .string("nl")]
                        if let description { label["description"] = .string(description) }
                        return .object(["freeFormServiceItem": .object(["category": .string(categoryName), "label": .object(label)])])
                    }
                })
            }
            return .object(location)
        }
    }
}

public extension GoogleBusinessProfile.Client {
    /// Sends `edit` to the location. With `validateOnly` Google checks it
    /// and changes nothing. `category` is the primary category id
    /// (`gcid:dog_trainer`), under which own services are filed.
    func update(
        _ edit: GoogleBusinessProfile.ProfileEdit,
        of location: GoogleBusinessProfile.LocationName,
        category: String,
        validateOnly: Bool
    ) async throws {
        var query = [URLQueryItem(name: "updateMask", value: edit.updateMask)]
        if validateOnly {
            query.append(.init(name: "validateOnly", value: "true"))
        }
        _ = try await google.send(
            Google.Request(
                .patch,
                base: Self.locationsBase,
                path: "/\(location.informationName)",
                query: query,
                body: try JSONEncoder().encode(edit.body(category: category)),
                scopes: [.businessManage]
            )
        )
    }
}

extension GoogleBusinessProfile.ProfileEdit {
    @_spi(Testing) public func requestBody(category: String) -> Google.JSON { body(category: category) }
}

private struct ProfileEditViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.business.invalid_profile_edit") }
    var message: String {
        "A profile edit needs a description or services. Description: 1–\(GoogleBusinessProfile.ProfileEdit.descriptionLimit) characters, no links. Services: predefined ids start with job_type_id:, names 1–\(GoogleBusinessProfile.ProfileEdit.serviceNameLimit) characters and unique, descriptions at most \(GoogleBusinessProfile.ProfileEdit.serviceDescriptionLimit)."
    }
}
