import Foundation
import Google

public extension GoogleBusinessProfile {
    /// Business Profile: accounts (Account Management v1), locations
    /// (Business Information v1), reviews and replies (My Business v4) and
    /// performance (Business Profile Performance v1).
    actor Client {
        public static let accountsBase = URL(string: "https://mybusinessaccountmanagement.googleapis.com/v1")!
        public static let locationsBase = URL(string: "https://mybusinessbusinessinformation.googleapis.com/v1")!
        public static let reviewsBase = URL(string: "https://mybusiness.googleapis.com/v4")!

        /// v4 allows at most 50 reviews per page.
        public static let reviewPageSize = 50

        let google: Google.Client

        public init(_ google: Google.Client) {
            self.google = google
        }

        public func accounts() async throws -> [Account] {
            try await Google.all { token in
                let response = try await self.google.send(
                    Google.Request(.get, base: Self.accountsBase, path: "/accounts", query: Self.page(token), scopes: [.businessManage]),
                    as: AccountsResponse.self
                )
                return .init(items: try (response.accounts ?? []).map { try $0.account() }, nextPageToken: response.nextPageToken)
            }
        }

        public func locations(in account: AccountName) async throws -> [Location] {
            try await Google.all { token in
                let response = try await self.google.send(
                    Google.Request(
                        .get,
                        base: Self.locationsBase,
                        path: "/\(account.raw)/locations",
                        query: [.init(name: "readMask", value: "name,title,metadata")] + Self.page(token),
                        scopes: [.businessManage]
                    ),
                    as: LocationsResponse.self
                )
                return .init(items: try (response.locations ?? []).map { try $0.location(in: account) }, nextPageToken: response.nextPageToken)
            }
        }

        /// Every review of `location`, newest update first, with Google's
        /// average and total from the first page.
        public func reviews(of location: LocationName) async throws -> ReviewListing {
            var averageRating: Double?
            var totalReviewCount: Int?
            var first = true
            let reviews = try await Google.all { (token: String?) -> Google.Page<Review> in
                let response = try await self.google.send(
                    Google.Request(
                        .get,
                        base: Self.reviewsBase,
                        path: "/\(location.raw)/reviews",
                        query: [
                            .init(name: "pageSize", value: String(Self.reviewPageSize)),
                            .init(name: "orderBy", value: "updateTime desc"),
                        ] + Self.page(token),
                        scopes: [.businessManage]
                    ),
                    as: ReviewsResponse.self
                )
                if first {
                    averageRating = response.averageRating
                    totalReviewCount = response.totalReviewCount
                    first = false
                }
                return .init(items: try (response.reviews ?? []).map { try $0.review() }, nextPageToken: response.nextPageToken)
            }
            return ReviewListing(location: location, reviews: reviews, averageRating: averageRating, totalReviewCount: totalReviewCount)
        }

        private static func page(_ token: String?) -> [URLQueryItem] {
            token.map { [.init(name: "pageToken", value: $0)] } ?? []
        }
    }
}

// MARK: Wire types

struct AccountsResponse: Decodable, Sendable {
    struct Account: Decodable, Sendable {
        let name: String?
        let accountName: String?
        let type: String?

        func account() throws -> GoogleBusinessProfile.Account {
            guard let name, let parsed = try? GoogleBusinessProfile.AccountName(name) else {
                throw Google.Failure.invalidResponse
            }
            return .init(name: parsed, accountName: accountName, type: type)
        }
    }

    let accounts: [Account]?
    let nextPageToken: String?
}

struct LocationsResponse: Decodable, Sendable {
    struct Location: Decodable, Sendable {
        struct Metadata: Decodable, Sendable {
            let placeId: String?
            let mapsUri: String?
        }

        let name: String?
        let title: String?
        let metadata: Metadata?

        func location(in account: GoogleBusinessProfile.AccountName) throws -> GoogleBusinessProfile.Location {
            guard let name, let parsed = try? GoogleBusinessProfile.LocationName(account: account, location: name) else {
                throw Google.Failure.invalidResponse
            }
            return .init(
                name: parsed,
                title: title,
                placeID: metadata?.placeId,
                mapsURL: metadata?.mapsUri.flatMap(URL.init(string:))
            )
        }
    }

    let locations: [Location]?
    let nextPageToken: String?
}

struct ReviewsResponse: Decodable, Sendable {
    struct Review: Decodable, Sendable {
        struct Reviewer: Decodable, Sendable {
            let displayName: String?
            let profilePhotoUrl: String?
            let isAnonymous: Bool?
        }

        struct Reply: Decodable, Sendable {
            let comment: String?
            let updateTime: String?
        }

        let name: String?
        let reviewer: Reviewer?
        let starRating: String?
        let comment: String?
        let createTime: String?
        let updateTime: String?
        let reviewReply: Reply?
        let reviewMediaItems: [MediaItem]?

        struct MediaItem: Decodable, Sendable {
            let thumbnailUrl: String?
            let thumbnailLabel: String?
            let videoUrl: String?

            var photo: GoogleBusinessProfile.ReviewPhoto? {
                guard videoUrl == nil, let url = thumbnailUrl.flatMap(URL.init(string:)), url.scheme == "https" else {
                    return nil
                }
                return .init(url: url, label: thumbnailLabel.flatMap { $0.isEmpty ? nil : $0 })
            }
        }

        func review() throws -> GoogleBusinessProfile.Review {
            guard let name, let parsed = try? GoogleBusinessProfile.ReviewName(name),
                  let createTime, let updateTime
            else {
                throw Google.Failure.invalidResponse
            }
            let text = comment?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(
                name: parsed,
                reviewer: .init(
                    displayName: reviewer?.displayName,
                    photoURL: reviewer?.profilePhotoUrl.flatMap(URL.init(string:)),
                    isAnonymous: reviewer?.isAnonymous ?? false
                ),
                rating: GoogleBusinessProfile.rating(starRating),
                comment: text.flatMap { $0.isEmpty ? nil : GoogleBusinessProfile.ReviewComment(parsing: $0) },
                createTime: createTime,
                updateTime: updateTime,
                reply: reviewReply.flatMap { reply in
                    reply.comment.map { GoogleBusinessProfile.ReviewReply(comment: $0, updateTime: reply.updateTime) }
                },
                photos: (reviewMediaItems ?? []).compactMap(\.photo)
            )
        }
    }

    let reviews: [Review]?
    let averageRating: Double?
    let totalReviewCount: Int?
    let nextPageToken: String?
}
