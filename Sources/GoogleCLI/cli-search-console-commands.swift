import Arguments
import Foundation
import Google
import GoogleSearchConsole

enum SearchConsoleCommand: ArgumentCommand {
    static let name = "search-console"

    static var children: [ArgumentCommandType] {
        [SearchConsoleSitesCommand.self, SearchConsoleQueryCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Search Console, read-only: the properties the login sees, and what organic Google Search showed and people clicked. Needs the `searchconsole` scope.")]
    }
}

private func searchConsoleClient(_ invocation: ParsedInvocation) async throws -> GoogleSearchConsole.Client {
    let profile = try Profile(invocation)
    return GoogleSearchConsole.Client(profile.client(try await profile.authorizer()))
}

enum SearchConsoleSitesCommand: RunnableArgumentCommand {
    static let name = "sites"

    static func components() throws -> [CommandComponentLowerable] {
        [about("List the Search Console properties the login sees, with its permission on each.")] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let sites = try await searchConsoleClient(invocation).sites()
        printTable(["SITE", "PERMISSION"], sites.map { [$0.url, $0.permission] })
    }
}

enum SearchConsoleQueryCommand: RunnableArgumentCommand {
    static let name = "query"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Organic Google Search: clicks, impressions, CTR and average position, grouped by the dimensions given (most clicks first; with only `date`, by day). `--by month` sums days into months. Search Console keeps 16 months and lags two to three days."),
            opt("site", as: String.self, help: "https://example.com/ or sc-domain:example.com; the only property the login sees when absent."),
            opt("dimensions", as: String.self, default: "query", help: "Comma-separated: query, page, date, country, device, searchAppearance. Empty for totals."),
            opt("from", as: String.self, default: "90daysAgo", help: "YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("to", as: String.self, default: "3daysAgo", help: "YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("limit", as: Int.self, default: 100, help: "At most this many rows."),
            opt("by", as: String.self, help: "month: replace the date dimension by its month and sum."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let client = try await searchConsoleClient(invocation)
        let site: String
        if let given = try invocation.value("site", as: String.self) {
            site = given
        } else {
            let sites = try await client.sites().map(\.url)
            guard sites.count == 1 else { throw CLIFailure.chooseSite(sites) }
            site = sites[0]
        }
        let dimensions = try (try invocation.value("dimensions", as: String.self) ?? "query")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { name in
                guard let dimension = GoogleSearchConsole.Dimension(rawValue: name) else {
                    throw CLIFailure.invalidChoice(name, GoogleSearchConsole.Dimension.allCases.map(\.rawValue))
                }
                return dimension
            }
        let byMonth = try invocation.value("by", as: String.self).map { value in
            guard value == "month" else { throw CLIFailure.invalidChoice(value, ["month"]) }
            return true
        } ?? false
        guard !byMonth || dimensions.contains(.date) else { throw CLIFailure.invalidChoice("--by month without date", ["add date to --dimensions"]) }

        let limit = try invocation.value("limit", as: Int.self) ?? 100
        let query = GoogleSearchConsole.Query(
            from: try Google.Day.resolve(try invocation.value("from", as: String.self) ?? "90daysAgo"),
            to: try Google.Day.resolve(try invocation.value("to", as: String.self) ?? "3daysAgo"),
            dimensions: dimensions,
            // Months need every day's row before summing.
            limit: byMonth ? GoogleSearchConsole.Client.pageSize : limit
        )
        var rows = try await client.query(query, site: site)

        if byMonth, let index = dimensions.firstIndex(of: .date) {
            var sums: [[String]: (clicks: Int, impressions: Int, weighted: Double)] = [:]
            for row in rows {
                var keys = row.keys
                keys[index] = String(keys[index].prefix(7))
                let current = sums[keys] ?? (0, 0, 0)
                sums[keys] = (current.clicks + row.clicks, current.impressions + row.impressions, current.weighted + row.position * Double(row.impressions))
            }
            rows = sums.map { keys, sum in
                GoogleSearchConsole.Row(
                    keys: keys,
                    clicks: sum.clicks,
                    impressions: sum.impressions,
                    ctr: sum.impressions == 0 ? 0 : Double(sum.clicks) / Double(sum.impressions),
                    position: sum.impressions == 0 ? 0 : sum.weighted / Double(sum.impressions)
                )
            }
            .sorted { $0.keys.lexicographicallyPrecedes($1.keys) }
            rows = Array(rows.prefix(limit))
        } else if dimensions == [.date] {
            rows.sort { $0.keys.lexicographicallyPrecedes($1.keys) }
        }

        printTable(
            dimensions.map { $0.rawValue.uppercased() } + ["CLICKS", "IMPRESSIONS", "CTR", "POSITION"],
            rows.map { row in
                row.keys + [String(row.clicks), String(row.impressions), String(format: "%.1f%%", row.ctr * 100), String(format: "%.1f", row.position)]
            }
        )
        print("site      \(site), \(query.from) to \(query.to), \(rows.count) rows")
    }
}
