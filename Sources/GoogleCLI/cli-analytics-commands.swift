import Arguments
import Foundation
import Google
import GoogleAnalytics

enum AnalyticsCommand: ArgumentCommand {
    static let name = "ga4"

    static var children: [ArgumentCommandType] {
        [AnalyticsPropertiesCommand.self, AnalyticsReportCommand.self, AnalyticsKeyEventsCommand.self, AnalyticsEnhancedMeasurementCommand.self]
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
        let property = try analyticsProperty(invocation, profile)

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

private func analyticsProperty(_ invocation: ParsedInvocation, _ profile: Profile) throws -> GoogleAnalytics.PropertyName {
    if let given = try invocation.value("property", as: String.self) {
        return try GoogleAnalytics.PropertyName(id: given)
    }
    guard let configured = profile.analyticsProperty else {
        throw CLIFailure.noProperty(profile.name)
    }
    return configured
}

enum AnalyticsKeyEventsCommand: RunnableArgumentCommand {
    static let name = "key-events"

    static var children: [ArgumentCommandType] {
        [AnalyticsKeyEventsSetCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("List the events GA4 counts as key events (conversions) on the property."),
            opt("property", as: String.self, help: "A GA4 property id; the profile's .analytics.property when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let property = try analyticsProperty(invocation, profile)
        let admin = GoogleAnalytics.Admin(profile.client(try await profile.authorizer()))
        let events = try await admin.keyEvents(of: property)
        printTable(
            ["EVENT", "COUNTING", "CUSTOM", "CAN UNMARK"],
            events.sorted { $0.eventName < $1.eventName }.map {
                [$0.eventName, $0.countingMethod, $0.custom ? "yes" : "no", $0.deletable ? "yes" : "no"]
            }
        )
    }
}

enum AnalyticsKeyEventsSetCommand: RunnableArgumentCommand {
    static let name = "set"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Make exactly these events the property's key events: mark the missing ones, unmark the rest. Prints the plan; changes GA4 only with --apply (needs the analytics.edit scope)."),
            arg("events", as: String.self, help: "Comma-separated event names, e.g. form_submit,phone_click."),
            flag("apply", negation: .none, help: "Make the changes. Without it, only the plan is printed."),
            opt("property", as: String.self, help: "A GA4 property id; the profile's .analytics.property when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let property = try analyticsProperty(invocation, profile)
        let wanted = Set(
            try invocation.require("events", as: String.self)
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        )
        for name in wanted {
            _ = try GoogleAnalytics.FieldName(name)
        }
        let admin = GoogleAnalytics.Admin(profile.client(try await profile.authorizer()))
        let plan = GoogleAnalytics.KeyEventPlan(current: try await admin.keyEvents(of: property), wanted: wanted)

        for name in plan.unchanged { print("keep      \(name)") }
        for name in plan.mark { print("mark      \(name)") }
        for event in plan.unmark { print("unmark    \(event.eventName)") }
        for event in plan.locked { print("locked    \(event.eventName) (GA4 does not allow unmarking it)") }

        guard try invocation.flag("apply") else {
            print(plan.isEmpty ? "nothing to change." : "plan only; run again with --apply to change GA4.")
            return
        }
        // Each change on its own: one GA4 refuses does not stop the others.
        var marked = 0
        var unmarked = 0
        var refused: [String] = []
        for name in plan.mark {
            do {
                try await admin.markKeyEvent(name, on: property)
                marked += 1
            } catch {
                refused.append("mark \(name): \(error.localizedDescription)")
            }
        }
        for event in plan.unmark {
            do {
                try await admin.unmarkKeyEvent(event)
                unmarked += 1
            } catch {
                refused.append("unmark \(event.eventName): \(error.localizedDescription)")
            }
        }
        for line in refused {
            print("refused   \(line)")
        }
        print(plan.isEmpty ? "nothing to change." : "applied: \(marked) marked, \(unmarked) unmarked, \(refused.count) refused.")
        if !refused.isEmpty {
            throw CLIFailure.partiallyApplied(refused.count)
        }
    }
}

enum AnalyticsEnhancedMeasurementCommand: RunnableArgumentCommand {
    static let name = "enhanced-measurement"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Show what GA4 collects on its own for each web stream of the property; with --form-interactions on|off and --apply, switch automatic form tracking (form_start/form_submit)."),
            opt("form-interactions", as: String.self, help: "on or off."),
            flag("apply", negation: .none, help: "Make the change. Without it, only the current settings and the intended change are printed."),
            opt("property", as: String.self, help: "A GA4 property id; the profile's .analytics.property when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let property = try analyticsProperty(invocation, profile)
        let admin = GoogleAnalytics.Admin(profile.client(try await profile.authorizer()))
        let wanted: Bool? = try invocation.value("form-interactions", as: String.self).map { value in
            switch value.lowercased() {
            case "on", "true": return true
            case "off", "false": return false
            default: throw CLIFailure.invalidSwitch(value)
            }
        }
        let apply = try invocation.flag("apply")

        for stream in try await admin.webStreams(of: property) {
            let settings = try await admin.enhancedMeasurement(of: stream)
            // Google's JSON leaves out switches that are off.
            func show(_ value: Bool?) -> String { (value ?? false) ? "on" : "off" }
            print("\(stream.displayName) \(stream.measurementID ?? "") \(stream.defaultURI ?? "")")
            print("  enhanced measurement \(show(settings.streamEnabled)): page changes \(show(settings.pageChangesEnabled)), scrolls \(show(settings.scrollsEnabled)), outbound clicks \(show(settings.outboundClicksEnabled)), site search \(show(settings.siteSearchEnabled)), video \(show(settings.videoEngagementEnabled)), downloads \(show(settings.fileDownloadsEnabled)), form interactions \(show(settings.formInteractionsEnabled))")
            guard let wanted, (settings.formInteractionsEnabled ?? false) != wanted else { continue }
            if apply {
                let updated = try await admin.setFormInteractions(wanted, on: stream)
                print("  form interactions now \(show(updated.formInteractionsEnabled))")
            } else {
                print("  would turn form interactions \(wanted ? "on" : "off"); run again with --apply")
            }
        }
    }
}
