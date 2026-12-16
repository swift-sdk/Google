import Foundation
import Google
import Primitives

public enum GoogleBusinessProfile {}

public extension GoogleBusinessProfile {
    /// `accounts/{accountId}`.
    struct AccountName: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([GoogleBusinessProfile.resourceRule(["accounts"])]).require(raw)
            self.raw = raw
        }

        public var id: String {
            String(raw.dropFirst("accounts/".count))
        }
    }

    /// `accounts/{accountId}/locations/{locationId}`: the form the v4 reviews
    /// API needs. Business Information returns bare `locations/{id}`, so a
    /// location always carries its account.
    struct LocationName: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([GoogleBusinessProfile.resourceRule(["accounts", "locations"])]).require(raw)
            self.raw = raw
        }

        public init(account: AccountName, location: String) throws(InvarianceFailure) {
            let id = location.hasPrefix("locations/") ? String(location.dropFirst("locations/".count)) : location
            try self.init("\(account.raw)/locations/\(id)")
        }

        public var account: AccountName {
            let ids = GoogleBusinessProfile.segments(raw, ["accounts", "locations"])!
            return try! AccountName("accounts/\(ids[0])")
        }
    }

    /// `accounts/{a}/locations/{l}/reviews/{reviewId}`.
    struct ReviewName: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([GoogleBusinessProfile.resourceRule(["accounts", "locations", "reviews"])]).require(raw)
            self.raw = raw
        }

        /// The last segment: the review's own id.
        public var id: String {
            String(raw.split(separator: "/").last ?? "")
        }
    }

    struct Account: Sendable, Hashable {
        public let name: AccountName
        public let accountName: String?
        public let type: String?
    }

    struct Location: Sendable, Hashable {
        public let name: LocationName
        public let title: String?
        public let placeID: String?
        /// Google's link to the location on Maps.
        public let mapsURL: URL?
    }

    struct Reviewer: Sendable, Hashable {
        public let displayName: String?
        public let photoURL: URL?
        public let isAnonymous: Bool
    }

    /// A review's text: Google appends a machine translation to reviews not
    /// written in the authorizing account's language.
    struct ReviewComment: Sendable, Hashable, Codable {
        public let original: String
        public let translation: String?

        public init(original: String, translation: String?) {
            self.original = original
            self.translation = translation
        }

        /// The translated form `"<original>\n\n(Translated by Google)\n<translation>"`
        /// (the marker in the account's language, such as `(Vertaald door
        /// Google)`), and the form with the translation first,
        /// `"(Translated by Google) <translation>\n\n(Original)\n<original>"`.
        /// Text without a marker is the original. Both parts are trimmed.
        public init(parsing text: String) {
            func trimmed(_ text: Substring) -> String {
                text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for marker in Self.originalMarkers {
                if let range = text.range(of: "\n\n\(marker)\n") {
                    var translation = trimmed(text[..<range.lowerBound])
                    for prefix in Self.translationMarkers where translation.hasPrefix(prefix) {
                        translation = trimmed(translation.dropFirst(prefix.count))
                    }
                    self.init(original: trimmed(text[range.upperBound...]), translation: translation.isEmpty ? nil : translation)
                    return
                }
            }
            for marker in Self.translationMarkers {
                if let range = text.range(of: "\n\n\(marker)\n") {
                    let translation = trimmed(text[range.upperBound...])
                    self.init(original: trimmed(text[..<range.lowerBound]), translation: translation.isEmpty ? nil : translation)
                    return
                }
            }
            self.init(original: trimmed(text[...]), translation: nil)
        }

        static let translationMarkers = ["(Translated by Google)", "(Vertaald door Google)"]
        static let originalMarkers = ["(Original)", "(Origineel)"]
    }

    struct ReviewReply: Sendable, Hashable, Codable {
        public let comment: String
        public let updateTime: String?
    }

    /// A photo the reviewer attached. Videos are not kept.
    struct ReviewPhoto: Sendable, Hashable {
        public let url: URL
        /// The reviewer's own label, when they gave one.
        public let label: String?
    }

    struct Review: Sendable, Hashable {
        public let name: ReviewName
        public let reviewer: Reviewer
        /// 1…5; `nil` when Google sends no or an unknown rating.
        public let rating: Int?
        /// `nil` for a rating without text.
        public let comment: ReviewComment?
        /// RFC 3339, exactly as Google sends it.
        public let createTime: String
        public let updateTime: String
        public let reply: ReviewReply?
        /// In Google's order; empty when the review has none.
        public let photos: [ReviewPhoto]
    }

    /// Every review of a location, with Google's own count to check against.
    struct ReviewListing: Sendable, Hashable {
        public let location: LocationName
        public let reviews: [Review]
        public let averageRating: Double?
        public let totalReviewCount: Int?

        public init(location: LocationName, reviews: [Review], averageRating: Double?, totalReviewCount: Int?) {
            self.location = location
            self.reviews = reviews
            self.averageRating = averageRating
            self.totalReviewCount = totalReviewCount
        }

        /// Google's total matches the reviews fetched.
        public var isComplete: Bool {
            totalReviewCount.map { $0 == reviews.count } ?? true
        }
    }
}

extension GoogleBusinessProfile {
    /// The ids of `raw` when it is exactly `kind/id/kind/id…` for `kinds`,
    /// with ids free of `/`, `..` and whitespace.
    static func segments(_ raw: String, _ kinds: [String]) -> [String]? {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == kinds.count * 2 else {
            return nil
        }
        var ids: [String] = []
        for (index, kind) in kinds.enumerated() {
            let id = parts[index * 2 + 1]
            guard parts[index * 2] == kind,
                  !id.isEmpty, id != "..", id != ".",
                  id.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            else {
                return nil
            }
            ids.append(id)
        }
        return ids
    }

    static func resourceRule(_ kinds: [String]) -> InvarianceRule<String> {
        .predicate(
            where: { segments($0, kinds) != nil },
            on_failure: { _ in InvarianceViolation(ResourceNameViolation(kinds: kinds)) }
        )
    }

    static func rating(_ star: String?) -> Int? {
        switch star {
        case "ONE": return 1
        case "TWO": return 2
        case "THREE": return 3
        case "FOUR": return 4
        case "FIVE": return 5
        default: return nil
        }
    }
}

private struct ResourceNameViolation: InvarianceReason {
    let kinds: [String]
    var code: InvarianceCode { .custom("google.business.invalid_resource_name") }
    var message: String { "Expected \(kinds.map { "\($0)/{id}" }.joined(separator: "/"))." }
}
