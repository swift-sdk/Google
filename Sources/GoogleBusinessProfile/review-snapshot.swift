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

        /// A photo the reviewer attached: file names under `media/`. Its URL
        /// is left out, as Google may issue a new one for the same photo.
        public struct Photo: Codable, Sendable, Hashable {
            public let file: String
            /// The same photo, smaller.
            public let small: String
            public let label: String?
        }

        public struct Entry: Codable, Sendable, Hashable {
            public let name: String
            public let reviewer: Reviewer
            public let rating: Int?
            public let comment: ReviewComment?
            public let createTime: String
            public let updateTime: String
            public let reply: ReviewReply?
            /// `nil` when the review has none.
            public let photos: [Photo]?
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

        /// `photos` (reviewers) and `media` (photos attached to reviews) map
        /// a stem, `photoStem(_:)` or a key of `mediaFiles(_:)`, to the
        /// downloaded file name.
        public init(_ listing: ReviewListing, photos: [String: String], media: [String: String], mapsURL: URL?) {
            schema = Self.schemaName
            location = listing.location.raw
            mapsUri = mapsURL?.absoluteString
            averageRating = listing.averageRating
            totalReviewCount = listing.totalReviewCount
            reviews = listing.reviews
                .map { review in
                    let attached = review.photos.enumerated().compactMap { index, photo -> Photo? in
                        let stem = Self.mediaStem(review, index)
                        guard let file = media[stem], let small = media["\(stem)-small"] else {
                            return nil
                        }
                        return Photo(file: file, small: small, label: photo.label)
                    }
                    return Entry(
                        name: review.name.raw,
                        reviewer: .init(
                            displayName: review.reviewer.displayName,
                            isAnonymous: review.reviewer.isAnonymous,
                            photo: review.reviewer.photoURL.flatMap { photos[Self.photoStem($0)] },
                            photoUrl: review.reviewer.photoURL?.absoluteString
                        ),
                        rating: review.rating,
                        comment: review.comment,
                        createTime: review.createTime,
                        updateTime: review.updateTime,
                        reply: review.reply,
                        photos: attached.isEmpty ? nil : attached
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

        /// What every file of an attached photo starts with.
        public static let mediaPrefix = "review-"

        /// Stem → URL of every photo attached to a review, in two sizes:
        /// `review-<hash>-<n>` (1200 px at most) and `…-small` (720 px). The
        /// hash covers the review's name and update time, so an edited
        /// review gets new files, whatever URLs Google issues.
        public static func mediaFiles(_ listing: ReviewListing) -> [String: URL] {
            var files: [String: URL] = [:]
            for review in listing.reviews {
                for (index, photo) in review.photos.enumerated() {
                    let stem = mediaStem(review, index)
                    files[stem] = sized(photo.url, 1200)
                    files["\(stem)-small"] = sized(photo.url, 720)
                }
            }
            return files
        }

        private static func mediaStem(_ review: Review, _ index: Int) -> String {
            "\(mediaPrefix)\(fnv1a("\(review.name.raw) \(review.updateTime)"))-\(index + 1)"
        }

        /// Google's image host takes the size after `=` (never enlarging);
        /// any other URL is left as it is.
        private static func sized(_ url: URL, _ side: Int) -> URL {
            guard url.host?.hasSuffix(".googleusercontent.com") == true else {
                return url
            }
            let base = url.absoluteString.prefix { $0 != "=" }
            return URL(string: "\(base)=w\(side)-h\(side)-k-no") ?? url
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
