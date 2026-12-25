import Foundation
import Google
import GoogleBusinessProfile
import TestFlows

enum BusinessTests {
    static let business = "https://www.googleapis.com/auth/business.manage"

    static func names() throws {
        let location = try GoogleBusinessProfile.LocationName("accounts/111/locations/222")
        try Expect.equal(location.account.raw, "accounts/111", "Location keeps its account")
        let joined = try GoogleBusinessProfile.LocationName(account: .init("accounts/111"), location: "locations/222")
        try Expect.equal(joined, location, "Business Information name joined with its account")
        _ = try GoogleBusinessProfile.ReviewName("accounts/111/locations/222/reviews/abc-DEF_9")
        try Expect.throwsError("Bare v1 location") { _ = try GoogleBusinessProfile.LocationName("locations/222") }
        try Expect.throwsError("Path injection") { _ = try GoogleBusinessProfile.LocationName("accounts/111/locations/..") }
        try Expect.throwsError("Extra segment") { _ = try GoogleBusinessProfile.AccountName("accounts/111/x") }
    }

    static func comments() throws {
        typealias Comment = GoogleBusinessProfile.ReviewComment
        try Expect.equal(
            Comment(parsing: "Heel goed.\n\n(Translated by Google)\nVery good."),
            Comment(original: "Heel goed.", translation: "Very good."),
            "Original first, English marker"
        )
        try Expect.equal(
            Comment(parsing: "Very good.\n\n(Vertaald door Google)\nHeel goed. "),
            Comment(original: "Very good.", translation: "Heel goed."),
            "Original first, Dutch marker, trimmed"
        )
        try Expect.equal(
            Comment(parsing: "(Translated by Google) Very good.\n\n(Original)\nHeel goed."),
            Comment(original: "Heel goed.", translation: "Very good."),
            "Translation first"
        )
        try Expect.equal(
            Comment(parsing: "  Line one.\nLine two (Translated by Google) inline.  "),
            Comment(original: "Line one.\nLine two (Translated by Google) inline.", translation: nil),
            "No marker on its own line: all original"
        )
    }

    static func photos() throws {
        typealias Snapshot = GoogleBusinessProfile.ReviewSnapshot
        try Expect.equal(
            Snapshot.photoStem(URL(string: "https://lh3.example.com/a/ACg8ocAAA_b-1=s120-c-rp-mo-br100")!),
            "ACg8ocAAA_b-1",
            "Token after /a/"
        )
        try Expect.equal(
            Snapshot.photoStem(URL(string: "https://lh3.example.com/a-/ALV-UjBBB=s120-c-rp-mo-ba3-br100")!),
            "ALV-UjBBB",
            "Token after /a-/"
        )
        let first = Snapshot.photoStem(URL(string: "https://lh3.example.com/other/photo-1")!)
        let second = Snapshot.photoStem(URL(string: "https://lh3.example.com/other/photo-2")!)
        try Expect.true(first.hasPrefix("url-") && first.count == 20, "Other URLs hash")
        try Expect.true(first != second, "Different URLs, different names")
        try Expect.equal(Snapshot.photoExtension(contentType: "image/png; charset=binary"), "png", "PNG")
        try Expect.equal(Snapshot.photoExtension(contentType: "image/webp"), "webp", "WebP")
        try Expect.equal(Snapshot.photoExtension(contentType: nil), "jpg", "Default jpg")
    }

    /// Two review pages, Google's totals on the first, then a snapshot.
    static func listingAndSnapshot() async throws {
        let server = FixtureServer { request, _ in
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            switch path {
            case Fixtures.tokenPath:
                return (200, Fixtures.token(scope: business), [:])
            case "/v1/accounts/111/locations":
                return (200, #"{"locations":[{"name":"locations/222","title":"Example","metadata":{"placeId":"place-1","mapsUri":"https://maps.example.com/?cid=1"}}]}"#, [:])
            case "/v4/accounts/111/locations/222/reviews":
                try Expect.true(query.contains("pageSize=50"), "Page size 50")
                if query.contains("pageToken=next") {
                    return (200, #"{"reviews":[\#(review("r2", time: "2024-01-01T10:00:00Z", photo: "/a-/ALV-UjBBB=s120", stars: "FOUR", comment: "Fine."))]}"#, [:])
                }
                return (200, #"{"reviews":[\#(review("r1", time: "2025-01-01T10:00:00Z", photo: "/a/ACg8ocAAA=s120", stars: "FIVE", comment: "Goed.\n\n(Translated by Google)\nGood.", media: #","reviewMediaItems":[{"thumbnailUrl":"https://lh3.googleusercontent.com/x/AAA=k-no","thumbnailLabel":"Rex"},{"thumbnailUrl":"https://lh3.googleusercontent.com/x/BBB=k-no","videoUrl":"https://video.example.com/1"}]"#))],"averageRating":4.5,"totalReviewCount":2,"nextPageToken":"next"}"#, [:])
            default:
                return (404, #"{"error":{"status":"NOT_FOUND"}}"#, [:])
            }
        }
        let google = Google.Client(
            authorizer: try Google.Authorizer(user: Fixtures.user(scopes: [business]), oauth: Google.OAuth(transport: server.transport)),
            transport: server.transport,
            sleep: { _ in }
        )
        let location = try GoogleBusinessProfile.LocationName("accounts/111/locations/222")
        let client = GoogleBusinessProfile.Client(google)
        let listing = try await client.reviews(of: location)
        let place = try await client.locations(in: location.account).first { $0.name == location }
        try Expect.equal(place?.mapsURL?.absoluteString, "https://maps.example.com/?cid=1", "Maps link of the location")

        try Expect.equal(listing.reviews.count, 2, "Both pages")
        try Expect.true(listing.isComplete, "Matches Google's total")
        try Expect.equal(listing.averageRating, 4.5, "Average from first page")
        try Expect.equal(listing.reviews.map(\.rating), [5, 4], "Star ratings")
        try Expect.equal(listing.reviews[0].comment?.translation, "Good.", "Comment split")

        let photos = Dictionary(uniqueKeysWithValues: listing.reviews.compactMap(\.reviewer.photoURL).map {
            (GoogleBusinessProfile.ReviewSnapshot.photoStem($0), GoogleBusinessProfile.ReviewSnapshot.photoStem($0) + ".png")
        })
        let wanted = GoogleBusinessProfile.ReviewSnapshot.mediaFiles(listing)
        try Expect.equal(wanted.count, 2, "One photo in two sizes; the video is left out")
        try Expect.true(wanted.keys.allSatisfy { $0.hasPrefix("review-") }, "Media names")
        try Expect.equal(
            Set(wanted.values.map(\.absoluteString)),
            ["https://lh3.googleusercontent.com/x/AAA=w1200-h1200-k-no", "https://lh3.googleusercontent.com/x/AAA=w720-h720-k-no"],
            "Media sizes"
        )
        let snapshot = GoogleBusinessProfile.ReviewSnapshot(listing, photos: photos, media: wanted.mapValues { _ in "x.jpg" }, mapsURL: place?.mapsURL)
        try Expect.equal(snapshot.mapsUri, "https://maps.example.com/?cid=1", "Maps link in the snapshot")
        try Expect.equal(snapshot.schema, "google.gbp.reviews/1", "Schema")
        try Expect.equal(snapshot.reviews.map(\.reviewer.photo), ["ACg8ocAAA.png", "ALV-UjBBB.png"], "Photos by stable name, newest first")

        try Expect.equal(snapshot.reviews[0].photos?.map(\.label), ["Rex"], "Attached photo with its label")
        try Expect.true(snapshot.reviews[1].photos == nil, "No photos, no field")

        let encoded = try snapshot.encoded()
        try Expect.equal(encoded, try snapshot.encoded(), "Stable bytes")
        let decoded = try JSONDecoder().decode(GoogleBusinessProfile.ReviewSnapshot.self, from: encoded)
        try Expect.equal(decoded, snapshot, "Round trip")

        let short = GoogleBusinessProfile.ReviewListing(location: location, reviews: [listing.reviews[0]], averageRating: 4.5, totalReviewCount: 2)
        try Expect.true(!short.isComplete, "A missing review is detected")
    }

    /// Read one review, reply with PUT, remove with DELETE.
    static func replies() async throws {
        typealias NewReply = GoogleBusinessProfile.NewReply
        try Expect.equal(try NewReply("  Dank je wel!\n").comment, "Dank je wel!", "Trimmed")
        try Expect.throwsError("Empty reply") { _ = try NewReply(" \n ") }
        try Expect.throwsError("Over 4096 bytes") { _ = try NewReply(String(repeating: "é", count: 2_049)) }
        _ = try NewReply(String(repeating: "é", count: 2_048))

        let path = "/v4/accounts/111/locations/222/reviews/r1"
        let server = FixtureServer { request, _ in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case (_, Fixtures.tokenPath):
                return (200, Fixtures.token(scope: business), [:])
            case ("GET", path):
                return (200, review("r1", time: "2025-01-01T10:00:00Z", photo: "/a/X=s120", stars: "FIVE", comment: "Top!"), [:])
            case ("PUT", path + "/reply"):
                try Expect.equal(Fixtures.body(request), #"{"comment":"Dank je wel!"}"#, "Reply body")
                return (200, #"{"comment":"Dank je wel!","updateTime":"2026-12-16T10:00:00Z"}"#, [:])
            case ("DELETE", path + "/reply"):
                return (200, "{}", [:])
            default:
                return (404, #"{"error":{"status":"NOT_FOUND"}}"#, [:])
            }
        }
        let client = GoogleBusinessProfile.Client(Google.Client(
            authorizer: try Google.Authorizer(user: Fixtures.user(scopes: [business]), oauth: Google.OAuth(transport: server.transport)),
            transport: server.transport,
            sleep: { _ in }
        ))
        let name = try GoogleBusinessProfile.ReviewName("accounts/111/locations/222/reviews/r1")
        try Expect.equal(name.id, "r1", "Review id")

        let fetched = try await client.review(name)
        try Expect.equal(fetched.comment?.original, "Top!", "One review")
        try Expect.true(fetched.reply == nil, "No reply yet")

        let posted = try await client.reply(try NewReply("Dank je wel!"), to: name)
        try Expect.equal(posted.comment, "Dank je wel!", "Posted reply")
        try Expect.equal(posted.updateTime, "2026-12-16T10:00:00Z", "Reply time")
        try await client.deleteReply(of: name)
        try Expect.equal(await server.count(path: path + "/reply"), 2, "PUT and DELETE")
    }

    private static func review(_ id: String, time: String, photo: String, stars: String, comment: String, media: String = "") -> String {
        let escaped = comment.replacingOccurrences(of: "\n", with: "\\n")
        return #"{"name":"accounts/111/locations/222/reviews/\#(id)","reviewer":{"displayName":"Reviewer \#(id)","profilePhotoUrl":"https://lh3.example.com\#(photo)"},"starRating":"\#(stars)","comment":"\#(escaped)","createTime":"\#(time)","updateTime":"\#(time)"\#(media)}"#
    }
}
