import Foundation
import Google
import GoogleAnalytics
import Testing

enum AnalyticsTests {
    static let readonly = "https://www.googleapis.com/auth/analytics.readonly"

    static func names() throws {
        try Expect.equal(try GoogleAnalytics.PropertyName(id: "123456789").raw, "properties/123456789", "Bare id")
        try Expect.equal(try GoogleAnalytics.PropertyName("properties/42").id, "42", "Full name")
        try Expect.throwsError("Not digits") { _ = try GoogleAnalytics.PropertyName("properties/p42") }
        try Expect.throwsError("Wrong kind") { _ = try GoogleAnalytics.PropertyName("accounts/42") }
        try Expect.throwsError("Path injection") { _ = try GoogleAnalytics.AccountName("accounts/1/../2") }
    }

    /// Two pages of account summaries, one account without properties.
    static func accountSummaries() async throws {
        let server = FixtureServer { request, _ in
            switch request.url?.path {
            case Fixtures.tokenPath:
                return (200, Fixtures.token(scope: readonly), [:])
            case "/v1beta/accountSummaries":
                if request.url?.query?.contains("pageToken=next") == true {
                    return (200, #"{"accountSummaries":[{"name":"accountSummaries/2","account":"accounts/2","displayName":"Empty"}]}"#, [:])
                }
                return (200, #"{"accountSummaries":[{"name":"accountSummaries/1","account":"accounts/1","displayName":"Example","propertySummaries":[{"property":"properties/111","displayName":"example.org","propertyType":"PROPERTY_TYPE_ORDINARY","parent":"accounts/1"}]}],"nextPageToken":"next"}"#, [:])
            default:
                return (404, #"{"error":{"status":"NOT_FOUND"}}"#, [:])
            }
        }
        let google = Google.Client(
            authorizer: try Google.Authorizer(user: Fixtures.user(scopes: [readonly]), oauth: Google.OAuth(transport: server.transport)),
            transport: server.transport,
            sleep: { _ in }
        )
        let accounts = try await GoogleAnalytics.Admin(google).accountSummaries()
        try Expect.equal(accounts.map(\.account.id), ["1", "2"], "Both pages")
        try Expect.equal(accounts[0].properties.map(\.name.id), ["111"], "Property id")
        try Expect.equal(accounts[0].properties.first?.kind, "ordinary", "Kind without prefix")
        try Expect.true(accounts[1].properties.isEmpty, "Account without properties")
    }
}
