import Foundation
import Google
import Primitives

public extension GoogleBusinessProfile {
    /// The owner's reply to a review, as it is to be posted: plain text,
    /// trimmed, within Google's limit.
    struct NewReply: Sendable, Hashable {
        /// Google's limit on a reply, in UTF-8 bytes.
        public static let byteLimit = 4_096

        public let comment: String

        public init(_ comment: String) throws(InvarianceFailure) {
            let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
            try Invariance([
                .predicate(
                    where: { (text: String) in !text.isEmpty && text.utf8.count <= Self.byteLimit },
                    on_failure: { _ in InvarianceViolation(NewReplyViolation()) }
                ),
            ]).require(text)
            self.comment = text
        }

        var body: Google.JSON {
            .object(["comment": .string(comment)])
        }
    }
}

public extension GoogleBusinessProfile.Client {
    /// One review, with its reply if it has one.
    func review(_ name: GoogleBusinessProfile.ReviewName) async throws -> GoogleBusinessProfile.Review {
        try await google.send(
            Google.Request(.get, base: Self.reviewsBase, path: "/\(name.raw)", scopes: [.businessManage]),
            as: ReviewsResponse.Review.self
        ).review()
    }

    /// Posts `reply` under the review, replacing any reply it has. Public
    /// at once; Google tells the reviewer.
    func reply(_ reply: GoogleBusinessProfile.NewReply, to review: GoogleBusinessProfile.ReviewName) async throws -> GoogleBusinessProfile.ReviewReply {
        let data = try await google.send(
            Google.Request(
                .put,
                base: Self.reviewsBase,
                path: "/\(review.raw)/reply",
                body: try JSONEncoder().encode(reply.body),
                scopes: [.businessManage],
                idempotent: true
            )
        )
        let posted = try JSONDecoder().decode(ReviewsResponse.Review.Reply.self, from: data)
        return .init(comment: posted.comment ?? reply.comment, updateTime: posted.updateTime)
    }

    /// Removes the reply under the review.
    func deleteReply(of review: GoogleBusinessProfile.ReviewName) async throws {
        _ = try await google.send(
            Google.Request(.delete, base: Self.reviewsBase, path: "/\(review.raw)/reply", scopes: [.businessManage], idempotent: true)
        )
    }
}

private struct NewReplyViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.business.invalid_reply") }
    var message: String {
        "A reply needs text, at most \(GoogleBusinessProfile.NewReply.byteLimit) bytes."
    }
}
