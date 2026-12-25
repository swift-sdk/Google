import Foundation
import Google
import GoogleAnalytics
import TestFlows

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

    /// A report over two pages: the body carries the request, offsets advance,
    /// and every row arrives.
    static func reportPages() async throws {
        let bodies = BodyLog()
        let server = FixtureServer { request, _ in
            switch request.url?.path {
            case Fixtures.tokenPath:
                return (200, Fixtures.token(scope: readonly), [:])
            case "/v1beta/properties/111:runReport":
                let body = Fixtures.body(request)
                await bodies.append(body)
                let header = #""dimensionHeaders":[{"name":"date"}],"metricHeaders":[{"name":"sessions","type":"TYPE_INTEGER"}],"rowCount":3"#
                if body.contains(#""offset":"0""#) {
                    return (200, "{\(header),\"rows\":[{\"dimensionValues\":[{\"value\":\"20261101\"}],\"metricValues\":[{\"value\":\"5\"}]},{\"dimensionValues\":[{\"value\":\"20261102\"}],\"metricValues\":[{\"value\":\"7\"}]}]}", [:])
                }
                return (200, "{\(header),\"rows\":[{\"dimensionValues\":[{\"value\":\"20261103\"}],\"metricValues\":[{\"value\":\"2\"}]}]}", [:])
            default:
                return (404, #"{"error":{"status":"NOT_FOUND"}}"#, [:])
            }
        }
        let google = Google.Client(
            authorizer: try Google.Authorizer(user: Fixtures.user(scopes: [readonly]), oauth: Google.OAuth(transport: server.transport)),
            transport: server.transport,
            sleep: { _ in }
        )
        let request = GoogleAnalytics.ReportRequest(
            dimensions: [try .init("date")],
            metrics: [try .init("sessions")],
            orderBy: try .init("date")
        )
        let report = try await GoogleAnalytics.Data(google).report(request, property: try .init(id: "111"))

        try Expect.equal(report.rows.map(\.dimensions), [["20261101"], ["20261102"], ["20261103"]], "All pages")
        try Expect.equal(report.rows.map(\.metrics), [["5"], ["7"], ["2"]], "Metric values")
        try Expect.equal(report.dimensions, ["date"], "Headers")
        let sent = await bodies.all
        try Expect.equal(sent.count, 2, "Two pages")
        try Expect.true(sent[0].contains(#""startDate":"28daysAgo""#) && sent[0].contains(#""endDate":"yesterday""#), "Default range")
        try Expect.true(sent[0].contains(#""dimensionName":"date""#), "Order by dimension")
        try Expect.true(sent[1].contains(#""offset":"2""#), "Second page offset")
        try Expect.throwsError("Bad date") { _ = try GoogleAnalytics.ReportDate("last week") }
        try Expect.throwsError("Bad field") { _ = try GoogleAnalytics.FieldName("sessions; drop") }
    }

    static func keyEventPlan() throws {
        func event(_ name: String, deletable: Bool = true) -> GoogleAnalytics.KeyEvent {
            .init(name: "properties/1/keyEvents/\(name)", eventName: name, countingMethod: "once_per_event", deletable: deletable, custom: true)
        }
        let current = [event("page_view"), event("form_submit"), event("scroll"), event("purchase", deletable: false)]
        let plan = GoogleAnalytics.KeyEventPlan(current: current, wanted: ["form_submit", "phone_click"])
        try Expect.equal(plan.mark, ["phone_click"], "Mark the missing one")
        try Expect.equal(plan.unmark.map(\.eventName), ["page_view", "scroll"], "Unmark the rest")
        try Expect.equal(plan.locked.map(\.eventName), ["purchase"], "Locked ones are reported, not touched")
        try Expect.equal(plan.unchanged, ["form_submit"], "Kept")
        try Expect.true(GoogleAnalytics.KeyEventPlan(current: [event("form_submit")], wanted: ["form_submit"]).isEmpty, "Nothing to do")
    }
}

actor BodyLog {
    private(set) var all: [String] = []

    func append(_ body: String) {
        all.append(body)
    }
}
