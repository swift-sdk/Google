import Foundation
import Google

public extension GoogleBusinessProfile {
    /// A location's reviews in neutral form (`google.gbp.reviews/1`), with
    /// nothing about any site. It holds no fetch time, so an unchanged
    /// location gives byte-identical output.
    struct ReviewSnapshot: Codable, Sendable, Hashable {
        public static let schemaName = "google.gbp.reviews/1"

        public struct Reviewer: Codable, Sendable, Hashable {
            public let displayName: String?
            public let isAnonymous: Bool
            /// File name under the snapshot's `photos/`; `nil` when there is
            /// no photo or it could not be downloaded.
            public let photo: String?
            public let photoUrl: String?
        }

        public struct Entry: Codable, Sendable, Hashable {
            public let name: String
            public let reviewer: Reviewer
            public let rating: Int?
            public let comment: ReviewComment?
            public let createTime: String
            public let updateTime: String
            public let reply: ReviewReply?
        }

        public let schema: String
        public let location: String
        /// Google's link to the location on Maps. Google gives no link to a
        /// single review; `nil` when the location is not on Maps.
        public let mapsUri: String?
        public let averageRating: Double?
        public let totalReviewCount: Int?
        /// Newest `createTime` first, then by name.
        public let reviews: [Entry]

        /// `photos` maps a review's photo URL to its downloaded file name.
        public init(_ listing: ReviewListing, photos: [URL: String], mapsURL: URL?) {
            schema = Self.schemaName
            location = listing.location.raw
            mapsUri = mapsURL?.absoluteString
            averageRating = listing.averageRating
            totalReviewCount = listing.totalReviewCount
            reviews = listing.reviews
                .map { review in
                    Entry(
                        name: review.name.raw,
                        reviewer: .init(
                            displayName: review.reviewer.displayName,
                            isAnonymous: review.reviewer.isAnonymous,
                            photo: review.reviewer.photoURL.flatMap { photos[$0] },
                            photoUrl: review.reviewer.photoURL?.absoluteString
                        ),
                        rating: review.rating,
                        comment: review.comment,
                        createTime: review.createTime,
                        updateTime: review.updateTime,
                        reply: review.reply
                    )
                }
                .sorted { ($0.createTime, $1.name) > ($1.createTime, $0.name) }
        }

        /// Stable, pretty JSON with a trailing newline.
        public func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(self) + Data("\n".utf8)
        }

        /// The stable file stem for a reviewer photo URL: the account token
        /// after `/a/` or `/a-/` up to the size suffix
        /// (`…/a-/ALV-UjX…=s120-c-rp-mo-br100` → `ALV-UjX…`). Any other URL
        /// gets `url-` and a 64-bit hash of the whole URL, never a truncated
        /// encoding, which collides.
        public static func photoStem(_ url: URL) -> String {
            let text = url.absoluteString
            for marker in ["/a/", "/a-/"] {
                if let range = text.range(of: marker) {
                    let token = text[range.upperBound...].prefix { $0 != "=" && $0 != "/" && $0 != "?" }
                    if !token.isEmpty, token.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                        return String(token)
                    }
                }
            }
            return "url-" + fnv1a(text)
        }

        /// The file extension for an image `Content-Type`; `jpg` when unknown.
        public static func photoExtension(contentType: String?) -> String {
            let type = contentType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            switch type {
            case "image/png": return "png"
            case "image/webp": return "webp"
            case "image/gif": return "gif"
            case "image/svg+xml": return "svg"
            default: return "jpg"
            }
        }

        private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

        /// 64-bit FNV-1a as 16 hex digits: stable across runs and platforms.
        private static func fnv1a(_ text: String) -> String {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            let hex = String(hash, radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }
    }
}
