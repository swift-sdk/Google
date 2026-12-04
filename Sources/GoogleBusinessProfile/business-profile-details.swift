import Foundation
import Google
import Primitives

public extension GoogleBusinessProfile {
    /// What the profile says about the business (Business Information v1).
    struct Details: Sendable, Hashable {
        public struct Category: Sendable, Hashable {
            /// `gcid:dog_trainer`.
            public let id: String
            public let name: String
        }

        public struct ServiceArea: Sendable, Hashable {
            /// `CUSTOMER_LOCATION_ONLY` (no public address) or
            /// `CUSTOMER_AND_BUSINESS_LOCATION`.
            public let businessType: String
            /// Place names as Google stores them ("Alkmaar, Netherlands").
            public let places: [String]
        }

        /// A listed service: Google's predefined one (`structured`) or a
        /// free-form one with its own name.
        public struct Service: Sendable, Hashable {
            public let name: String
            public let description: String?
            public let structured: Bool
        }

        public let title: String?
        public let primaryCategory: Category?
        public let additionalCategories: [Category]
        public let serviceArea: ServiceArea?
        public let address: [String]
        public let phone: String?
        public let website: URL?
        public let description: String?
        public let services: [Service]
        /// `MONDAY 09:00–17:00`, one line per period.
        public let hours: [String]
        /// `OPEN`, `CLOSED_TEMPORARILY`, `CLOSED_PERMANENTLY`.
        public let openStatus: String?
        /// Edits Google has not yet accepted (`metadata.hasPendingEdits`).
        public let pendingEdits: Bool
        /// Whether the owner controls what the profile shows
        /// (`metadata.hasVoiceOfMerchant`); false while it is held for
        /// verification.
        public let voiceOfMerchant: Bool?
        /// Google changed something the owner set (`metadata.hasGoogleUpdated`).
        public let googleUpdated: Bool
    }

    /// A post on the profile (My Business v4 `localPosts`).
    struct Post: Sendable, Hashable {
        public let name: String
        public let summary: String
        /// `STANDARD`, `EVENT`, `OFFER`, `ALERT`.
        public let topicType: String
        /// `LIVE`, `PROCESSING`, `REJECTED`.
        public let state: String
        public let createTime: String?
        public let action: String?
        public let actionURL: URL?
        /// Where Google shows the post.
        public let searchURL: URL?
    }

    /// A post to publish: text, an optional button and an optional photo.
    struct NewPost: Sendable, Hashable {
        public enum Action: String, Sendable, Hashable, CaseIterable {
            case learnMore = "LEARN_MORE"
            case book = "BOOK"
            case signUp = "SIGN_UP"
            case call = "CALL"

            /// The CLI's spelling: `learn-more`, `book`, `sign-up`, `call`.
            public var flag: String {
                rawValue.lowercased().replacingOccurrences(of: "_", with: "-")
            }

            public init?(flag: String) {
                guard let action = Self.allCases.first(where: { $0.flag == flag.lowercased() }) else {
                    return nil
                }
                self = action
            }
        }

        /// Google's limit on a post's text.
        public static let summaryLimit = 1_500

        public let summary: String
        public let action: Action?
        /// The button's link; `call` uses the profile's phone number and takes none.
        public let actionURL: URL?
        /// A public `https` image Google fetches.
        public let photoURL: URL?

        public init(summary: String, action: Action? = nil, actionURL: URL? = nil, photoURL: URL? = nil) throws(InvarianceFailure) {
            let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            try Invariance([
                .predicate(
                    where: { (post: (String, Action?, URL?, URL?)) in
                        let (text, action, link, photo) = post
                        guard !text.isEmpty, text.count <= Self.summaryLimit else { return false }
                        switch action {
                        case nil: guard link == nil else { return false }
                        case .call?: guard link == nil else { return false }
                        case _?: guard link?.scheme == "https" else { return false }
                        }
                        return photo.map { $0.scheme == "https" } ?? true
                    },
                    on_failure: { _ in InvarianceViolation(NewPostViolation()) }
                ),
            ]).require((text, action, actionURL, photoURL))
            self.summary = text
            self.action = action
            self.actionURL = actionURL
            self.photoURL = photoURL
        }

        var body: Google.JSON {
            var post: [String: Google.JSON] = [
                "languageCode": .string("nl"),
                "summary": .string(summary),
                "topicType": .string("STANDARD"),
            ]
            if let action {
                var button: [String: Google.JSON] = ["actionType": .string(action.rawValue)]
                if let actionURL {
                    button["url"] = .string(actionURL.absoluteString)
                }
                post["callToAction"] = .object(button)
            }
            if let photoURL {
                post["media"] = .array([.object(["mediaFormat": .string("PHOTO"), "sourceUrl": .string(photoURL.absoluteString)])])
            }
            return .object(post)
        }
    }
}

public extension GoogleBusinessProfile.LocationName {
    /// `locations/{id}`, the name Business Information v1 uses.
    var informationName: String { performanceName }
}

public extension GoogleBusinessProfile.Client {
    static let detailsMask = "name,title,categories,serviceArea,storefrontAddress,phoneNumbers,websiteUri,profile,regularHours,openInfo,serviceItems,metadata"

    func details(of location: GoogleBusinessProfile.LocationName) async throws -> GoogleBusinessProfile.Details {
        let data = try await google.send(
            Google.Request(
                .get,
                base: Self.locationsBase,
                path: "/\(location.informationName)",
                query: [.init(name: "readMask", value: Self.detailsMask)],
                scopes: [.businessManage]
            )
        )
        return try GoogleBusinessProfile.decodeDetails(data)
    }

    /// Google's business categories whose name contains `search`, in the
    /// language and region given (what the profile editor offers).
    func categories(matching search: String, region: String = "NL", language: String = "nl") async throws -> [GoogleBusinessProfile.Details.Category] {
        try await Google.all { token in
            let data = try await self.google.send(
                Google.Request(
                    .get,
                    base: Self.locationsBase,
                    path: "/categories",
                    query: [
                        .init(name: "regionCode", value: region),
                        .init(name: "languageCode", value: language),
                        .init(name: "filter", value: "displayName=\(search)"),
                        .init(name: "view", value: "BASIC"),
                        .init(name: "pageSize", value: "100"),
                    ] + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? []),
                    scopes: [.businessManage]
                )
            )
            return try GoogleBusinessProfile.decodeCategoryPage(data)
        }
    }

    /// Google's predefined services for a category (`gcid:dog_trainer`):
    /// the structured services the profile editor offers with it.
    func serviceTypes(of category: String, region: String = "NL", language: String = "nl") async throws -> [GoogleBusinessProfile.Details.Category] {
        let id = category.hasPrefix("categories/") ? category : "categories/\(category)"
        let data = try await google.send(
            Google.Request(
                .get,
                base: Self.locationsBase,
                path: "/categories:batchGet",
                query: [
                    .init(name: "names", value: id),
                    .init(name: "regionCode", value: region),
                    .init(name: "languageCode", value: language),
                    .init(name: "view", value: "FULL"),
                ],
                scopes: [.businessManage]
            )
        )
        return try GoogleBusinessProfile.decodeServiceTypes(data)
    }

    func posts(of location: GoogleBusinessProfile.LocationName) async throws -> [GoogleBusinessProfile.Post] {
        try await Google.all { token in
            let data = try await self.google.send(
                Google.Request(
                    .get,
                    base: Self.reviewsBase,
                    path: "/\(location.raw)/localPosts",
                    query: [.init(name: "pageSize", value: "100")] + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? []),
                    scopes: [.businessManage]
                )
            )
            return try GoogleBusinessProfile.decodePostPage(data)
        }
    }

    /// Publishes a post; it shows on Google once Google has reviewed it.
    func create(_ post: GoogleBusinessProfile.NewPost, on location: GoogleBusinessProfile.LocationName) async throws -> GoogleBusinessProfile.Post {
        let data = try await google.send(
            Google.Request(
                .post,
                base: Self.reviewsBase,
                path: "/\(location.raw)/localPosts",
                body: try JSONEncoder().encode(post.body),
                scopes: [.businessManage]
            )
        )
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        guard let created = GoogleBusinessProfile.post(body) else {
            throw Google.Failure.invalidResponse
        }
        return created
    }
}

extension GoogleBusinessProfile {
    @_spi(Testing) public static func decodeDetails(_ data: Data) throws -> Details {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        func category(_ json: Google.JSON?) -> Details.Category? {
            guard let json, let id = json["name"]?.string else { return nil }
            return .init(id: id.replacingOccurrences(of: "categories/", with: ""), name: json["displayName"]?.string ?? id)
        }
        let area = body["serviceArea"].map { area in
            Details.ServiceArea(
                businessType: area["businessType"]?.string ?? "",
                places: (area["places"]?["placeInfos"]?.array ?? []).compactMap { $0["placeName"]?.string }
            )
        }
        let address = body["storefrontAddress"].map { address in
            (address["addressLines"]?.array ?? []).compactMap(\.string)
                + [[address["postalCode"]?.string, address["locality"]?.string].compactMap { $0 }.joined(separator: " ")]
        }?.filter { !$0.isEmpty } ?? []
        let services = (body["serviceItems"]?.array ?? []).compactMap { item -> Details.Service? in
            if let free = item["freeFormServiceItem"], let name = free["label"]?["displayName"]?.string {
                return .init(name: name, description: free["label"]?["description"]?.string, structured: false)
            }
            if let structured = item["structuredServiceItem"], let id = structured["serviceTypeId"]?.string {
                return .init(name: id, description: structured["description"]?.string, structured: true)
            }
            return nil
        }
        let hours = (body["regularHours"]?["periods"]?.array ?? []).map { period -> String in
            func time(_ json: Google.JSON?) -> String {
                String(format: "%02d:%02d", int(json?["hours"]) ?? 0, int(json?["minutes"]) ?? 0)
            }
            return "\(period["openDay"]?.string ?? "?") \(time(period["openTime"]))–\(time(period["closeTime"]))"
        }
        return Details(
            title: body["title"]?.string,
            primaryCategory: category(body["categories"]?["primaryCategory"]),
            additionalCategories: (body["categories"]?["additionalCategories"]?.array ?? []).compactMap { category($0) },
            serviceArea: area,
            address: address,
            phone: body["phoneNumbers"]?["primaryPhone"]?.string,
            website: body["websiteUri"]?.string.flatMap(URL.init(string:)),
            description: body["profile"]?["description"]?.string,
            services: services,
            hours: hours,
            openStatus: body["openInfo"]?["status"]?.string,
            pendingEdits: body["metadata"]?["hasPendingEdits"]?.bool ?? false,
            voiceOfMerchant: body["metadata"]?["hasVoiceOfMerchant"]?.bool,
            googleUpdated: body["metadata"]?["hasGoogleUpdated"]?.bool ?? false
        )
    }

    @_spi(Testing) public static func decodeCategoryPage(_ data: Data) throws -> Google.Page<Details.Category> {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        let items = (body["categories"]?.array ?? []).compactMap { json -> Details.Category? in
            guard let id = json["name"]?.string else { return nil }
            return .init(id: id.replacingOccurrences(of: "categories/", with: ""), name: json["displayName"]?.string ?? id)
        }
        return .init(items: items, nextPageToken: body["nextPageToken"]?.string)
    }

    /// Service types of the categories in a `categories:batchGet` answer, as
    /// id (`job_type_id:dog_training`) and display name.
    @_spi(Testing) public static func decodeServiceTypes(_ data: Data) throws -> [Details.Category] {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        return (body["categories"]?.array ?? []).flatMap { category in
            (category["serviceTypes"]?.array ?? []).compactMap { json -> Details.Category? in
                guard let id = json["serviceTypeId"]?.string else { return nil }
                return .init(id: id, name: json["displayName"]?.string ?? id)
            }
        }
    }

    @_spi(Testing) public static func decodePostPage(_ data: Data) throws -> Google.Page<Post> {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        return .init(items: (body["localPosts"]?.array ?? []).compactMap(post), nextPageToken: body["nextPageToken"]?.string)
    }

    static func post(_ json: Google.JSON) -> Post? {
        guard let name = json["name"]?.string else { return nil }
        return Post(
            name: name,
            summary: json["summary"]?.string ?? "",
            topicType: json["topicType"]?.string ?? "",
            state: json["state"]?.string ?? "",
            createTime: json["createTime"]?.string,
            action: json["callToAction"]?["actionType"]?.string,
            actionURL: json["callToAction"]?["url"]?.string.flatMap(URL.init(string:)),
            searchURL: json["searchUrl"]?.string.flatMap(URL.init(string:))
        )
    }

    private static func int(_ value: Google.JSON?) -> Int? {
        switch value {
        case .string(let text): Int(text)
        case .number(let number): Int(number)
        default: nil
        }
    }
}

private struct NewPostViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.business.invalid_post") }
    var message: String {
        "A post needs text (at most \(GoogleBusinessProfile.NewPost.summaryLimit) characters); a button other than call needs an https link, call takes none; a photo must be https."
    }
}
