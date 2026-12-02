import Arguments
import Foundation
import Google
import GoogleAnalytics

enum AnalyticsCommand: ArgumentCommand {
    static let name = "ga4"

    static var children: [ArgumentCommandType] {
        [AnalyticsPropertiesCommand.self, AnalyticsReportCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Google Analytics 4, read-only. Needs the `analytics` scope (`google authorize --scopes analytics`).")]
    }
}

enum AnalyticsPropertiesCommand: RunnableArgumentCommand {
    static let name = "properties"

    static func components() throws -> [CommandComponentLowerable] {
        [about("List every GA4 account and property the profile's login can see. The property id is what reports run against (the number after /p in GA4's URLs).")]
            + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let admin = GoogleAnalytics.Admin(profile.client(try await profile.authorizer()))
        let accounts = try await admin.accountSummaries()
        guard !accounts.isEmpty else {
            let account = (try? await profile.user().account) ?? "this login"
            print("No GA4 accounts are visible to \(account). Give it access in GA4 (Admin → Account access management), or authorize the profile with the account that owns the property.")
            return
        }
        var rows: [[String]] = []
        for account in accounts {
            if account.properties.isEmpty {
                rows.append([account.displayName, account.account.id, "-", "-", ""])
            }
            for property in account.properties {
                rows.append([account.displayName, account.account.id, property.displayName, property.name.id, property.kind])
            }
        }
        printTable(["ACCOUNT", "ACCOUNT ID", "PROPERTY", "PROPERTY ID", "KIND"], rows)
    }
}

enum AnalyticsReportCommand: RunnableArgumentCommand {
    static let name = "report"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Run a GA4 report: dimensions and metrics over a date range, as a table. Names are GA4's API names (developers.google.com/analytics/devguides/reporting/data/v1/api-schema)."),
            opt("dimensions", as: String.self, default: "date", help: "Comma-separated, e.g. date, sessionDefaultChannelGroup, sessionSourceMedium, landingPage, eventName, deviceCategory. Empty for totals only."),
            opt("metrics", as: String.self, default: "sessions,totalUsers,engagedSessions,keyEvents", help: "Comma-separated, e.g. sessions, totalUsers, engagedSessions, keyEvents, eventCount, screenPageViews."),
            opt("from", as: String.self, default: "28daysAgo", help: "YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("to", as: String.self, default: "yesterday", help: "YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("order", as: String.self, help: "Order by this dimension (ascending) or metric (descending); the first dimension when absent."),
            opt("limit", as: Int.self, help: "At most this many rows."),
            opt("property", as: String.self, help: "A GA4 property id; the profile's .analytics.property when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let property: GoogleAnalytics.PropertyName
        if let given = try invocation.value("property", as: String.self) {
            property = try GoogleAnalytics.PropertyName(id: given)
        } else if let configured = profile.analyticsProperty {
            property = configured
        } else {
            throw CLIFailure.noProperty(profile.name)
        }

        func names(_ option: ParamName, _ fallback: String) throws -> [GoogleAnalytics.FieldName] {
            try (try invocation.value(option, as: String.self) ?? fallback)
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { try GoogleAnalytics.FieldName($0) }
        }
        let dimensions = try names("dimensions", "date")
        let metrics = try names("metrics", "sessions,totalUsers,engagedSessions,keyEvents")
        let order = try invocation.value("order", as: String.self).map { try GoogleAnalytics.FieldName($0) } ?? dimensions.first

        let request = GoogleAnalytics.ReportRequest(
            dimensions: dimensions,
            metrics: metrics,
            from: try GoogleAnalytics.ReportDate(try invocation.value("from", as: String.self) ?? "28daysAgo"),
            to: try GoogleAnalytics.ReportDate(try invocation.value("to", as: String.self) ?? "yesterday"),
            orderBy: order,
            limit: try invocation.value("limit", as: Int.self)
        )
        let data = GoogleAnalytics.Data(profile.client(try await profile.authorizer()))
        let report = try await data.report(request, property: property)

        let rows = report.rows.map { row in
            zip(report.dimensions, row.dimensions).map { name, value in display(name, value) } + row.metrics.map(number)
        }
        printTable(report.dimensions + report.metrics, rows)

        // Totals over the rows shown, for additive metrics.
        if !report.dimensions.isEmpty, report.rows.count > 1 {
            let totals = report.metrics.indices.map { index -> String in
                guard !nonAdditive.contains(report.metrics[index]) else { return "" }
                let sum = report.rows.compactMap { Double($0.metrics[index]) }.reduce(0, +)
                return number(String(sum))
            }
            print("total     " + zip(report.metrics, totals).filter { !$0.1.isEmpty }.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        }
        if report.rowCount > report.rows.count {
            print("rows      \(report.rows.count) of \(report.rowCount)")
        }
        if report.thresholded {
            print("note      GA4 withheld or grouped some rows (thresholding); small counts may be missing.")
        }
    }

    /// Averages and rates: summing them means nothing.
    static let nonAdditive: Set<String> = [
        "totalUsers", "activeUsers", "newUsers", "engagementRate", "bounceRate",
        "averageSessionDuration", "sessionsPerUser", "screenPageViewsPerSession",
        "sessionKeyEventRate", "userKeyEventRate",
    ]

    static func display(_ dimension: String, _ value: String) -> String {
        if dimension == "date", value.count == 8 {
            let chars = Array(value)
            return String(chars[0..<4]) + "-" + String(chars[4..<6]) + "-" + String(chars[6..<8])
        }
        return value
    }

    static func number(_ value: String) -> String {
        guard let double = Double(value) else { return value }
        if double == double.rounded(), abs(double) < 1e15 {
            return String(Int(double))
        }
        return String(format: "%.3f", double)
    }
}
