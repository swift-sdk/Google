import Arguments
import Foundation
import Google
import GoogleAds
import Readers

enum AdsCommand: ArgumentCommand {
    static let name = "ads"

    static var children: [ArgumentCommandType] {
        [AdsCustomersCommand.self, AdsLinkCommand.self, AdsQueryCommand.self, AdsConversionActionCommand.self, AdsCampaignCommand.self, AdsNegativeKeywordsCommand.self, AdsKeywordCommand.self, AdsNetworkCommand.self, AdsAIMaxCommand.self, AdsKeywordVolumeCommand.self, AdsAssetsCommand.self, AdsResponsiveSearchAdCommand.self, AdsAdGroupCommand.self, AdsAdGroupKeywordsCommand.self, AdsAdCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Google Ads. Needs the `ads` scope.")]
    }
}

private func adsClient(_ invocation: ParsedInvocation) async throws -> GoogleAds.Client {
    let profile = try Profile(invocation)
    return GoogleAds.Client(profile.client(try await profile.authorizer()))
}

enum AdsCustomersCommand: RunnableArgumentCommand {
    static let name = "customers"

    static func components() throws -> [CommandComponentLowerable] {
        [about("List the Ads accounts the login reaches directly, with their managers.")] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let ads = try await adsClient(invocation)
        print("api       v\(try await ads.apiVersion())")
        var rows: [[String]] = []
        for id in try await ads.accessibleCustomers() {
            do {
                let customer = try await ads.customer(id)
                let managers = customer.isManager ? [] : try await ads.managerLinks(of: id)
                rows.append([
                    customer.name,
                    id.description,
                    customer.isManager ? "manager" : "client",
                    customer.currency ?? "",
                    managers.map { "\($0.manager) (\($0.status.lowercased()))" }.joined(separator: ", "),
                ])
            } catch {
                rows.append(["?", id.description, "", "", "unreadable: \(error.localizedDescription)"])
            }
        }
        printTable(["NAME", "CUSTOMER ID", "KIND", "CURRENCY", "MANAGERS"], rows)
    }
}

enum AdsLinkCommand: RunnableArgumentCommand {
    static let name = "link"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Link a client account under a manager: the manager invites, the client accepts (the login must reach both). Prints the plan; --apply does it."),
            opt("manager", as: String.self, arity: .required, help: "The manager account id, e.g. 123-456-7890."),
            opt("client", as: String.self, arity: .required, help: "The client account id."),
            flag("apply", negation: .none, help: "Send the invitation and accept it."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let manager = try GoogleAds.CustomerID(try invocation.require("manager", as: String.self))
        let client = try GoogleAds.CustomerID(try invocation.require("client", as: String.self))
        let ads = try await adsClient(invocation)

        let existing = try await ads.managerLinks(of: client).filter { $0.manager == manager }
        if existing.contains(where: { $0.status == "ACTIVE" }) {
            print("\(client) is already linked under \(manager).")
            return
        }
        let pending = existing.first { $0.status == "PENDING" }
        print(pending == nil ? "invite    \(manager) invites \(client)" : "invite    already pending")
        print("accept    \(client) accepts \(manager)")
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }

        if pending == nil {
            try await ads.invite(client, from: manager)
        }
        guard let link = try await ads.managerLinks(of: client).first(where: { $0.manager == manager && $0.status == "PENDING" }) else {
            print("The invitation is not visible on \(client) yet; run again in a minute.")
            return
        }
        try await ads.accept(link, as: client)
        let status = try await ads.managerLinks(of: client).first { $0.manager == manager }?.status ?? "?"
        print("linked    \(client) under \(manager): \(status.lowercased())")
    }
}

enum AdsQueryCommand: RunnableArgumentCommand {
    static let name = "query"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Run a GAQL query and print every row as a table (columns are the fields' paths, money in micros as Google returns it)."),
            arg("gaql", as: String.self, help: "e.g. \"SELECT campaign.name, metrics.cost_micros FROM campaign WHERE segments.date DURING LAST_30_DAYS\"."),
            opt("customer", as: String.self, arity: .required, help: "The account to query, e.g. 123-456-7890."),
            opt("login", as: String.self, help: "A manager to act through (login-customer-id)."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let login = try invocation.value("login", as: String.self).map { try GoogleAds.CustomerID($0) }
        let rows = try await adsClient(invocation).search(try invocation.require("gaql", as: String.self), in: customer, login: login)

        var columns: [String] = []
        let flat = rows.map { row -> [String: String] in
            var values: [String: String] = [:]
            flatten(row, "", into: &values)
            for key in values.keys.sorted() where !columns.contains(key) && !key.hasSuffix("resourceName") {
                columns.append(key)
            }
            return values
        }
        printTable(columns, flat.map { row in columns.map { row[$0] ?? "" } })
        print("rows      \(rows.count)")
    }

    static func flatten(_ value: Google.JSON, _ path: String, into values: inout [String: String]) {
        switch value {
        case .object(let object):
            for (key, child) in object {
                flatten(child, path.isEmpty ? key : "\(path).\(key)", into: &values)
            }
        case .array(let items):
            values[path] = items.map { item -> String in
                var nested: [String: String] = [:]
                flatten(item, "", into: &nested)
                return nested.values.sorted().joined(separator: "/")
            }.joined(separator: ", ")
        case .string(let text):
            values[path] = text
        case .number(let number):
            values[path] = number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let flag):
            values[path] = flag ? "true" : "false"
        case .null:
            values[path] = ""
        }
    }
}

enum AdsConversionActionCommand: RunnableArgumentCommand {
    static let name = "conversion-action"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Change a conversion action by its exact name: status (enabled, hidden, removed) and whether it is primary (counts in Conversions and steers bidding) or secondary (reported in All conversions only). Prints the plan; --apply changes it."),
            arg("name", as: String.self, help: "The conversion action's name, as `google ads query` shows it."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("status", as: String.self, help: "enabled, hidden or removed."),
            opt("primary", as: String.self, help: "true (primary) or false (secondary)."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let name = try invocation.require("name", as: String.self)
        let ads = try await adsClient(invocation)
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let rows = try await ads.search(
            "SELECT conversion_action.resource_name, conversion_action.name, conversion_action.status, conversion_action.primary_for_goal FROM conversion_action WHERE conversion_action.name = '\(escaped)'",
            in: customer
        )
        guard rows.count == 1, let action = rows.first?["conversionAction"], let resource = action["resourceName"]?.string else {
            print(rows.isEmpty ? "No conversion action named '\(name)'." : "\(rows.count) conversion actions are named '\(name)'; refusing to guess.")
            return
        }

        var fields: [String: Google.JSON] = [:]
        if let status = try invocation.value("status", as: String.self) {
            guard ["enabled", "hidden", "removed"].contains(status.lowercased()) else { throw CLIFailure.invalidSwitch(status) }
            if action["status"]?.string != status.uppercased() {
                fields["status"] = .string(status.uppercased())
            }
        }
        if let primary = try invocation.value("primary", as: String.self) {
            guard ["true", "false"].contains(primary) else { throw CLIFailure.invalidSwitch(primary) }
            if (action["primaryForGoal"]?.bool ?? false) != (primary == "true") {
                fields["primaryForGoal"] = .bool(primary == "true")
            }
        }
        print("action    \(name): status \(action["status"]?.string ?? "?"), \((action["primaryForGoal"]?.bool ?? false) ? "primary" : "secondary")")
        guard !fields.isEmpty else {
            print("nothing to change.")
            return
        }
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            print("set       \(key) = \(value.string ?? (value.bool.map { $0 ? "true" : "false" } ?? "?"))")
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        if fields["status"] == .string("REMOVED") {
            // The API removes with a remove operation, not a status.
            try await ads.remove("conversionActions", resourceName: resource, in: customer)
            fields["status"] = nil
        }
        if !fields.isEmpty {
            try await ads.update("conversionActions", resourceName: resource, fields: fields, in: customer)
        }
        print("applied.")
    }
}

/// The campaign named exactly `name`: its resource name, status and negative keywords.
private func campaign(named name: String, in customer: GoogleAds.CustomerID, ads: GoogleAds.Client) async throws -> (resource: String, status: String, negatives: [String])? {
    let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    let rows = try await ads.search(
        "SELECT campaign.resource_name, campaign.status FROM campaign WHERE campaign.name = '\(escaped)' AND campaign.status != REMOVED",
        in: customer
    )
    guard rows.count == 1, let resource = rows[0]["campaign"]?["resourceName"]?.string else {
        print(rows.isEmpty ? "No campaign named '\(name)'." : "\(rows.count) campaigns are named '\(name)'; refusing to guess.")
        return nil
    }
    let negatives = try await ads.search(
        "SELECT campaign_criterion.keyword.text FROM campaign_criterion WHERE campaign.resource_name = '\(resource)' AND campaign_criterion.negative = TRUE AND campaign_criterion.type = KEYWORD",
        in: customer
    ).compactMap { $0["campaignCriterion"]?["keyword"]?["text"]?.string }
    return (resource, rows[0]["campaign"]?["status"]?.string ?? "?", negatives)
}

enum AdsCampaignCommand: RunnableArgumentCommand {
    static let name = "campaign"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Pause or enable a campaign by its exact name. Prints the plan; --apply changes it."),
            arg("name", as: String.self, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("status", as: String.self, arity: .required, help: "paused or enabled."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let name = try invocation.require("name", as: String.self)
        let status = try invocation.require("status", as: String.self).uppercased()
        guard ["PAUSED", "ENABLED"].contains(status) else { throw CLIFailure.invalidSwitch(status) }
        let ads = try await adsClient(invocation)
        guard let found = try await campaign(named: name, in: customer, ads: ads) else { return }
        print("campaign  \(name): \(found.status) -> \(status)")
        guard found.status != status else {
            print("nothing to change.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        try await ads.update("campaigns", resourceName: found.resource, fields: ["status": .string(status)], in: customer)
        print("applied.")
    }
}

enum AdsNegativeKeywordsCommand: RunnableArgumentCommand {
    static let name = "negative-keywords"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Add phrase-match negative keywords to a campaign (a search containing the phrase no longer shows the ads). Lists the existing ones; prints the plan; --apply adds the missing ones."),
            arg("campaign", as: String.self, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("add", as: String.self, help: "Comma-separated phrases to exclude."),
            flag("apply", negation: .none, help: "Add them."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let name = try invocation.require("campaign", as: String.self)
        let ads = try await adsClient(invocation)
        guard let found = try await campaign(named: name, in: customer, ads: ads) else { return }
        print("existing  \(found.negatives.isEmpty ? "none" : found.negatives.sorted().joined(separator: ", "))")
        let wanted = (try invocation.value("add", as: String.self) ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let missing = wanted.filter { !found.negatives.map { $0.lowercased() }.contains($0) }
        for phrase in missing { print("add       \"\(phrase)\" (phrase)") }
        guard !missing.isEmpty else {
            print("nothing to add.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        try await ads.addNegativeKeywords(missing, toCampaign: found.resource, in: customer)
        print("applied: \(missing.count) added.")
    }
}

private func gaqlString(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
}

enum AdsKeywordCommand: RunnableArgumentCommand {
    static let name = "keyword"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Pause or enable a keyword by its text in a campaign (every ad group and match type with that exact text, unless --match-type narrows it). Prints the plan; --apply changes it."),
            arg("text", as: String.self, help: "The keyword text."),
            opt("campaign", as: String.self, arity: .required, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("status", as: String.self, arity: .required, help: "paused or enabled."),
            opt("match-type", as: String.self, help: "broad, phrase or exact."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let text = try invocation.require("text", as: String.self)
        let campaign = try invocation.require("campaign", as: String.self)
        let status = try invocation.require("status", as: String.self).uppercased()
        guard ["PAUSED", "ENABLED"].contains(status) else { throw CLIFailure.invalidSwitch(status) }
        var query = "SELECT ad_group.name, ad_group_criterion.resource_name, ad_group_criterion.status, ad_group_criterion.keyword.match_type FROM ad_group_criterion WHERE campaign.name = '\(gaqlString(campaign))' AND ad_group_criterion.keyword.text = '\(gaqlString(text))' AND ad_group_criterion.status != REMOVED"
        if let match = try invocation.value("match-type", as: String.self) {
            guard ["broad", "phrase", "exact"].contains(match.lowercased()) else { throw CLIFailure.invalidSwitch(match) }
            query += " AND ad_group_criterion.keyword.match_type = \(match.uppercased())"
        }
        let ads = try await adsClient(invocation)
        let rows = try await ads.search(query, in: customer)
        guard !rows.isEmpty else {
            print("No keyword '\(text)' in campaign '\(campaign)'.")
            return
        }
        var changes: [String] = []
        for row in rows {
            let current = row["adGroupCriterion"]?["status"]?.string ?? "?"
            let match = row["adGroupCriterion"]?["keyword"]?["matchType"]?.string ?? "?"
            print("keyword   \(row["adGroup"]?["name"]?.string ?? "?") | \(text) [\(match.lowercased())]: \(current) -> \(status)")
            if current != status, let resource = row["adGroupCriterion"]?["resourceName"]?.string {
                changes.append(resource)
            }
        }
        guard !changes.isEmpty else {
            print("nothing to change.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        for resource in changes {
            try await ads.update("adGroupCriteria", resourceName: resource, fields: ["status": .string(status)], in: customer)
        }
        print("applied: \(changes.count) changed.")
    }
}

enum AdsNetworkCommand: RunnableArgumentCommand {
    static let name = "network"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Switch a search campaign's Display network or search partners on or off. Prints the plan; --apply changes it."),
            arg("campaign", as: String.self, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("display", as: String.self, help: "on or off."),
            opt("partners", as: String.self, help: "on or off (Google search partners)."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let name = try invocation.require("campaign", as: String.self)
        let ads = try await adsClient(invocation)
        let rows = try await ads.search(
            "SELECT campaign.resource_name, campaign.network_settings.target_content_network, campaign.network_settings.target_partner_search_network, campaign.network_settings.target_search_network FROM campaign WHERE campaign.name = '\(gaqlString(name))' AND campaign.status != REMOVED",
            in: customer
        )
        guard rows.count == 1, let campaign = rows.first?["campaign"], let resource = campaign["resourceName"]?.string else {
            print(rows.isEmpty ? "No campaign named '\(name)'." : "\(rows.count) campaigns are named '\(name)'.")
            return
        }
        func flag(_ option: ParamName) throws -> Bool? {
            try invocation.value(option, as: String.self).map { value in
                switch value.lowercased() {
                case "on": return true
                case "off": return false
                default: throw CLIFailure.invalidSwitch(value)
                }
            }
        }
        var settings: [String: Google.JSON] = [:]
        var mask: [String] = []
        let current = campaign["networkSettings"]
        if let display = try flag("display") {
            print("display   \((current?["targetContentNetwork"]?.bool ?? false) ? "on" : "off") -> \(display ? "on" : "off")")
            if (current?["targetContentNetwork"]?.bool ?? false) != display {
                settings["targetContentNetwork"] = .bool(display)
                mask.append("networkSettings.targetContentNetwork")
            }
        }
        if let partners = try flag("partners") {
            // The search network setting is Google's name for search partners.
            print("partners  \((current?["targetSearchNetwork"]?.bool ?? false) ? "on" : "off") -> \(partners ? "on" : "off")")
            if (current?["targetSearchNetwork"]?.bool ?? false) != partners {
                settings["targetSearchNetwork"] = .bool(partners)
                mask.append("networkSettings.targetSearchNetwork")
            }
        }
        guard !mask.isEmpty else {
            print("nothing to change.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        try await ads.update("campaigns", resourceName: resource, fields: ["networkSettings": .object(settings)], mask: mask.joined(separator: ","), in: customer)
        print("applied.")
    }
}

/// Callouts, a structured snippet, a call asset and sitelinks for a campaign.
enum AdsAIMaxCommand: RunnableArgumentCommand {
    static let name = "ai-max"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Show a search campaign's AI Max and automatic text settings; --off switches AI Max, text customization and final URL expansion off together. Prints the plan; --apply changes it."),
            arg("campaign", as: String.self, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            flag("off", negation: .none, help: "Switch AI Max off."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let name = try invocation.require("campaign", as: String.self)
        let ads = try await adsClient(invocation)
        let rows = try await ads.search(
            "SELECT campaign.resource_name, campaign.ai_max_setting.enable_ai_max, campaign.asset_automation_settings FROM campaign WHERE campaign.name = '\(gaqlString(name))' AND campaign.status != REMOVED",
            in: customer
        )
        guard rows.count == 1, let campaign = rows.first?["campaign"], let resource = campaign["resourceName"]?.string else {
            print(rows.isEmpty ? "No campaign named '\(name)'." : "\(rows.count) campaigns are named '\(name)'.")
            return
        }
        let enabled = campaign["aiMaxSetting"]?["enableAiMax"]?.bool ?? false
        let current = campaign["assetAutomationSettings"]?.array ?? []
        print("ai max    \(enabled ? "on" : "off")")
        for setting in current {
            print("automatic \(setting["assetAutomationType"]?.string ?? "?"): \(setting["assetAutomationStatus"]?.string ?? "?")")
        }
        guard try invocation.flag("off") else { return }

        // Google refuses AI Max off while either of these is opted in, so they go in one update.
        let dependent = ["FINAL_URL_EXPANSION_TEXT_ASSET_AUTOMATION", "TEXT_ASSET_AUTOMATION"]
        func isDependent(_ setting: Google.JSON) -> Bool {
            setting["assetAutomationType"]?.string.map(dependent.contains) ?? false
        }
        let optedIn = current.contains { isDependent($0) && $0["assetAutomationStatus"]?.string == "OPTED_IN" }
        guard enabled || optedIn else {
            print("nothing to change.")
            return
        }
        print("set       AI Max off; \(dependent.joined(separator: ", ")) opted out")
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        // The list is sent whole, other automation types as they were.
        let settings = current.filter { !isDependent($0) } + dependent.map { type in
            Google.JSON.object(["assetAutomationType": .string(type), "assetAutomationStatus": .string("OPTED_OUT")])
        }
        try await ads.update(
            "campaigns",
            resourceName: resource,
            fields: [
                "aiMaxSetting": .object(["enableAiMax": .bool(false)]),
                "assetAutomationSettings": .array(settings),
            ],
            mask: "aiMaxSetting.enableAiMax,assetAutomationSettings",
            in: customer
        )
        print("applied.")
    }
}

enum AdsKeywordVolumeCommand: RunnableArgumentCommand {
    static let name = "keyword-volume"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Keyword Planner's monthly Google searches per keyword: the average and each of the last twelve months, for a region (default Noord-Holland) in Dutch. Read only."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("keywords", as: String.self, arity: .required, help: "Comma-separated keywords."),
            opt("location", as: String.self, help: "Comma-separated geo target constant ids; default 20766 (Noord-Holland). 2528 is the Netherlands."),
            opt("language", as: String.self, help: "Language constant id; default 1010 (Dutch)."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let keywords = try invocation.require("keywords", as: String.self)
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let locations = (try invocation.value("location", as: String.self) ?? "20766")
            .split(separator: ",").map { "geoTargetConstants/\($0.trimmingCharacters(in: .whitespaces))" }
        let language = "languageConstants/\(try invocation.value("language", as: String.self) ?? "1010")"
        let results = try await adsClient(invocation).keywordHistoricalMetrics(keywords, locations: locations, language: language, in: customer)

        var months: [String] = []
        var rows: [(text: String, average: String, competition: String, byMonth: [String: String])] = []
        for result in results {
            let metrics = result["keywordMetrics"]
            var byMonth: [String: String] = [:]
            for volume in metrics?["monthlySearchVolumes"]?.array ?? [] {
                guard let year = volume["year"].map(number), let month = volume["month"]?.string else { continue }
                let key = "\(year)-\(monthNumber(month))"
                if !months.contains(key) { months.append(key) }
                byMonth[key] = volume["monthlySearches"].map(number) ?? "0"
            }
            rows.append((result["text"]?.string ?? "?", metrics?["avgMonthlySearches"].map(number) ?? "-", metrics?["competition"]?.string?.lowercased() ?? "", byMonth))
        }
        months.sort()
        printTable(["KEYWORD", "AVG", "COMPETITION"] + months, rows.map { row in [row.text, row.average, row.competition] + months.map { row.byMonth[$0] ?? "" } })
        let missing = keywords.filter { keyword in !rows.contains { $0.text.lowercased() == keyword.lowercased() } }
        if !missing.isEmpty {
            print("no data   \(missing.joined(separator: ", "))")
        }
    }

    /// The API sends int64 as strings and small numbers as numbers.
    private static func number(_ value: Google.JSON) -> String {
        if let text = value.string { return text }
        if case .number(let number) = value { return String(Int(number)) }
        return "?"
    }

    private static func monthNumber(_ name: String) -> String {
        let names = ["JANUARY", "FEBRUARY", "MARCH", "APRIL", "MAY", "JUNE", "JULY", "AUGUST", "SEPTEMBER", "OCTOBER", "NOVEMBER", "DECEMBER"]
        guard let index = names.firstIndex(of: name) else { return name }
        return String(format: "%02d", index + 1)
    }
}

enum AdsAssetsCommand: RunnableArgumentCommand {
    static let name = "assets"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Show a campaign's assets (and the account-wide ones); with --callout/--snippet/--call/--sitelink, create the missing ones and attach them to the campaign. Prints the plan; --apply does it."),
            arg("campaign", as: String.self, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("callouts", as: String.self, help: "Semicolon-separated callout texts (max 25 characters each)."),
            opt("snippet", as: String.self, help: "Header:value,value,value (header in English, e.g. Service catalog; at least 3 values, max 25 characters each)."),
            opt("call", as: String.self, help: "A phone number, e.g. 0612345678 (country NL)."),
            opt("sitelinks", as: String.self, help: "Semicolon-separated text|https-url|line 1|line 2 (text max 25, lines max 35)."),
            flag("apply", negation: .none, help: "Create and attach them."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let name = try invocation.require("campaign", as: String.self)
        let ads = try await adsClient(invocation)
        let campaigns = try await ads.search("SELECT campaign.resource_name FROM campaign WHERE campaign.name = '\(gaqlString(name))' AND campaign.status != REMOVED", in: customer)
        guard campaigns.count == 1, let campaign = campaigns.first?["campaign"]?["resourceName"]?.string else {
            print(campaigns.isEmpty ? "No campaign named '\(name)'." : "\(campaigns.count) campaigns are named '\(name)'.")
            return
        }
        let existing = try await ads.search(
            "SELECT campaign.resource_name, campaign.status, campaign_asset.field_type, asset.callout_asset.callout_text, asset.sitelink_asset.link_text, asset.call_asset.phone_number, asset.structured_snippet_asset.header, asset.structured_snippet_asset.values FROM campaign_asset WHERE campaign.resource_name = '\(campaign)' AND campaign_asset.status != REMOVED",
            in: customer
        )
        var have: Set<String> = []
        for row in existing {
            let asset = row["asset"]
            let text = asset?["calloutAsset"]?["calloutText"]?.string ?? asset?["sitelinkAsset"]?["linkText"]?.string
                ?? asset?["callAsset"]?["phoneNumber"]?.string ?? asset?["structuredSnippetAsset"]?["header"]?.string ?? ""
            let type = row["campaignAsset"]?["fieldType"]?.string ?? "?"
            print("existing  \(type.lowercased()): \(text)")
            have.insert("\(type)|\(text)")
        }

        var planned: [(fieldType: String, asset: Google.JSON, label: String)] = []
        for text in (try invocation.value("callouts", as: String.self) ?? "").split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
            guard text.count <= 25 else { throw CLIFailure.tooLong(text, 25) }
            if !have.contains("CALLOUT|\(text)") {
                planned.append(("CALLOUT", .object(["calloutAsset": .object(["calloutText": .string(text)])]), "callout: \(text)"))
            }
        }
        if let snippet = try invocation.value("snippet", as: String.self) {
            let parts = snippet.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { throw CLIFailure.invalidSwitch(snippet) }
            let values = parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard values.count >= 3 else { throw CLIFailure.invalidSwitch(snippet) }
            for value in values where value.count > 25 { throw CLIFailure.tooLong(value, 25) }
            if !have.contains("STRUCTURED_SNIPPET|\(parts[0])") {
                planned.append(("STRUCTURED_SNIPPET", .object(["structuredSnippetAsset": .object([
                    "header": .string(parts[0]),
                    "values": .array(values.map { .string($0) }),
                ])]), "snippet: \(parts[0]): \(values.joined(separator: ", "))"))
            }
        }
        if let phone = try invocation.value("call", as: String.self) {
            if !have.contains(where: { $0.hasPrefix("CALL|") }) {
                planned.append(("CALL", .object(["callAsset": .object(["countryCode": .string("NL"), "phoneNumber": .string(phone)])]), "call: \(phone)"))
            }
        }
        for spec in (try invocation.value("sitelinks", as: String.self) ?? "").split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
            let fields = spec.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 4, fields[1].hasPrefix("https://") else { throw CLIFailure.invalidSwitch(spec) }
            guard fields[0].count <= 25 else { throw CLIFailure.tooLong(fields[0], 25) }
            for line in fields[2...3] where line.count > 35 { throw CLIFailure.tooLong(line, 35) }
            if !have.contains("SITELINK|\(fields[0])") {
                planned.append(("SITELINK", .object([
                    "sitelinkAsset": .object(["linkText": .string(fields[0]), "description1": .string(fields[2]), "description2": .string(fields[3])]),
                    "finalUrls": .array([.string(fields[1])]),
                ]), "sitelink: \(fields[0]) -> \(fields[1])"))
            }
        }
        for item in planned { print("add       \(item.label)") }
        guard !planned.isEmpty else {
            print("nothing to add.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        let assets = try await ads.create("assets", planned.map(\.asset), in: customer)
        guard assets.count == planned.count else { throw Google.Failure.invalidResponse }
        _ = try await ads.create("campaignAssets", zip(assets, planned).map { asset, item in
            .object(["campaign": .string(campaign), "asset": .string(asset), "fieldType": .string(item.fieldType)])
        }, in: customer)
        print("applied: \(planned.count) assets created and attached.")
    }
}

/// The ad group named `name` in `campaign`: resource name and status.
private func adGroup(_ name: String, campaign: String, in customer: GoogleAds.CustomerID, ads: GoogleAds.Client) async throws -> (resource: String, status: String)? {
    let rows = try await ads.search(
        "SELECT ad_group.resource_name, ad_group.status FROM ad_group WHERE campaign.name = '\(gaqlString(campaign))' AND ad_group.name = '\(gaqlString(name))' AND ad_group.status != REMOVED",
        in: customer
    )
    guard rows.count == 1, let resource = rows[0]["adGroup"]?["resourceName"]?.string else {
        print(rows.isEmpty ? "No ad group '\(name)' in '\(campaign)'." : "\(rows.count) ad groups are named '\(name)'.")
        return nil
    }
    return (resource, rows[0]["adGroup"]?["status"]?.string ?? "?")
}

enum AdsResponsiveSearchAdCommand: ArgumentCommand {
    static let name = "rsa"

    static var children: [ArgumentCommandType] {
        [AdsResponsiveSearchAdCreateCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Responsive search ads.")]
    }
}

enum AdsResponsiveSearchAdCreateCommand: RunnableArgumentCommand {
    static let name = "create"

    struct File: Decodable {
        struct Ad: Decodable {
            let adGroup: String
            let finalUrl: String
            let path1: String?
            let path2: String?
            let headlines: [String]
            let descriptions: [String]
            /// Text → position it is pinned to: HEADLINE_1…3 or DESCRIPTION_1…2.
            let pins: [String: String]?
        }

        static let headlinePins: Set<String> = ["HEADLINE_1", "HEADLINE_2", "HEADLINE_3"]
        static let descriptionPins: Set<String> = ["DESCRIPTION_1", "DESCRIPTION_2"]

        let campaign: String
        let customer: String
        let ads: [Ad]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Create responsive search ads from a JSON file ({campaign, customer, ads: [{adGroup, finalUrl, path1, path2, headlines, descriptions, pins}]}; pins is optional, text to HEADLINE_1…3 or DESCRIPTION_1…2; other fields are ignored). Checks Google's limits first (3-15 headlines of at most 30 characters, 2-4 descriptions of at most 90, paths of at most 15, https URL). Prints the plan; --apply creates them, enabled, beside the existing ads."),
            opt("file", as: String.self, arity: .required, help: "The JSON file."),
            flag("apply", negation: .none, help: "Create the ads."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let path = try invocation.require("file", as: String.self)
        let file = try JSONDecoder().decode(File.self, from: DataFileReader(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)).read().data)
        let customer = try GoogleAds.CustomerID(file.customer)
        for ad in file.ads {
            guard (3...15).contains(ad.headlines.count), (2...4).contains(ad.descriptions.count), ad.finalUrl.hasPrefix("https://") else {
                throw CLIFailure.invalidSwitch("ad for \(ad.adGroup)")
            }
            for text in ad.headlines where text.count > 30 { throw CLIFailure.tooLong(text, 30) }
            for text in ad.descriptions where text.count > 90 { throw CLIFailure.tooLong(text, 90) }
            for text in [ad.path1, ad.path2].compactMap({ $0 }) where text.count > 15 { throw CLIFailure.tooLong(text, 15) }
            for (text, field) in ad.pins ?? [:] {
                let headline = ad.headlines.contains(text) && File.headlinePins.contains(field)
                let description = ad.descriptions.contains(text) && File.descriptionPins.contains(field)
                guard headline || description else { throw CLIFailure.invalidSwitch("pin \(field) for \"\(text)\" in \(ad.adGroup)") }
            }
        }
        let ads = try await adsClient(invocation)
        var planned: [(group: String, ad: File.Ad)] = []
        for ad in file.ads {
            guard let group = try await adGroup(ad.adGroup, campaign: file.campaign, in: customer, ads: ads) else { return }
            print("create    \(ad.adGroup) (\(group.status.lowercased())): \(ad.headlines.count) headlines, \(ad.descriptions.count) descriptions, \(ad.pins?.count ?? 0) pinned -> \(ad.finalUrl)")
            planned.append((group.resource, ad))
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        let created = try await ads.create("adGroupAds", planned.map { item -> Google.JSON in
            let pins = item.ad.pins ?? [:]
            let asset: (String) -> Google.JSON = { text in
                var fields: [String: Google.JSON] = ["text": .string(text)]
                if let field = pins[text] { fields["pinnedField"] = .string(field) }
                return .object(fields)
            }
            var rsa: [String: Google.JSON] = [
                "headlines": .array(item.ad.headlines.map(asset)),
                "descriptions": .array(item.ad.descriptions.map(asset)),
            ]
            if let path1 = item.ad.path1 { rsa["path1"] = .string(path1) }
            if let path2 = item.ad.path2 { rsa["path2"] = .string(path2) }
            return .object([
                "adGroup": .string(item.group),
                "status": .string("ENABLED"),
                "ad": .object(["finalUrls": .array([.string(item.ad.finalUrl)]), "responsiveSearchAd": .object(rsa)]),
            ])
        }, in: customer)
        for name in created { print("created   \(name)") }
        print("applied: \(created.count) ads created; Google reviews them before they serve.")
    }
}

enum AdsAdGroupCommand: RunnableArgumentCommand {
    static let name = "ad-group"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Pause or enable an ad group. Prints the plan; --apply changes it."),
            arg("name", as: String.self, help: "The ad group's name."),
            opt("campaign", as: String.self, arity: .required, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("status", as: String.self, arity: .required, help: "paused or enabled."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let status = try invocation.require("status", as: String.self).uppercased()
        guard ["PAUSED", "ENABLED"].contains(status) else { throw CLIFailure.invalidSwitch(status) }
        let ads = try await adsClient(invocation)
        let name = try invocation.require("name", as: String.self)
        guard let group = try await adGroup(name, campaign: try invocation.require("campaign", as: String.self), in: customer, ads: ads) else { return }
        print("ad group  \(name): \(group.status) -> \(status)")
        guard group.status != status else {
            print("nothing to change.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        try await ads.update("adGroups", resourceName: group.resource, fields: ["status": .string(status)], in: customer)
        print("applied.")
    }
}

enum AdsAdGroupKeywordsCommand: RunnableArgumentCommand {
    static let name = "keywords"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Set an ad group's keywords: add phrase keywords and negative phrases, and with --pause-others pause every other keyword in it. Prints the plan; --apply does it."),
            arg("ad-group", as: String.self, help: "The ad group's name."),
            opt("campaign", as: String.self, arity: .required, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("phrase", as: String.self, help: "Semicolon-separated phrase-match keywords to have enabled."),
            opt("negative", as: String.self, help: "Semicolon-separated negative phrases for this ad group."),
            flag("pause-others", negation: .none, help: "Pause enabled keywords not in --phrase."),
            flag("apply", negation: .none, help: "Make the changes."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let ads = try await adsClient(invocation)
        let name = try invocation.require("ad-group", as: String.self)
        guard let group = try await adGroup(name, campaign: try invocation.require("campaign", as: String.self), in: customer, ads: ads) else { return }
        func list(_ option: ParamName) throws -> [String] {
            (try invocation.value(option, as: String.self) ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let phrases = try list("phrase")
        let negatives = try list("negative")
        let rows = try await ads.search(
            "SELECT ad_group_criterion.resource_name, ad_group_criterion.keyword.text, ad_group_criterion.keyword.match_type, ad_group_criterion.status, ad_group_criterion.negative FROM ad_group_criterion WHERE ad_group.resource_name = '\(group.resource)' AND ad_group_criterion.type = KEYWORD AND ad_group_criterion.status != REMOVED",
            in: customer
        )
        struct Keyword { let resource: String; let text: String; let match: String; let status: String; let negative: Bool }
        let keywords: [Keyword] = rows.compactMap { row in
            guard let c = row["adGroupCriterion"], let resource = c["resourceName"]?.string, let text = c["keyword"]?["text"]?.string else { return nil }
            return Keyword(resource: resource, text: text.lowercased(), match: c["keyword"]?["matchType"]?.string ?? "", status: c["status"]?.string ?? "", negative: c["negative"]?.bool ?? false)
        }
        let positive = keywords.filter { !$0.negative }
        let addPhrases = phrases.filter { p in !positive.contains { $0.text == p.lowercased() && $0.match == "PHRASE" } }
        let enablePhrases = positive.filter { k in k.match == "PHRASE" && k.status == "PAUSED" && phrases.map { $0.lowercased() }.contains(k.text) }
        let addNegatives = negatives.filter { n in !keywords.contains { $0.negative && $0.text == n.lowercased() } }
        let pause = try invocation.flag("pause-others")
            ? positive.filter { k in k.status == "ENABLED" && !(k.match == "PHRASE" && phrases.map { $0.lowercased() }.contains(k.text)) }
            : []
        print("ad group  \(name): \(positive.filter { $0.status == "ENABLED" }.count) enabled keywords now")
        for p in addPhrases { print("add       \"\(p)\" (phrase)") }
        for k in enablePhrases { print("enable    \"\(k.text)\" (phrase)") }
        for n in addNegatives { print("negative  \"\(n)\" (phrase)") }
        if !pause.isEmpty { print("pause     \(pause.count) other keywords (\(pause.prefix(5).map(\.text).joined(separator: ", "))\(pause.count > 5 ? ", …" : ""))") }
        guard !(addPhrases.isEmpty && enablePhrases.isEmpty && addNegatives.isEmpty && pause.isEmpty) else {
            print("nothing to change.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        let creates: [Google.JSON] = addPhrases.map { p in
            .object(["adGroup": .string(group.resource), "status": .string("ENABLED"), "keyword": .object(["text": .string(p), "matchType": .string("PHRASE")])])
        } + addNegatives.map { n in
            .object(["adGroup": .string(group.resource), "negative": .bool(true), "keyword": .object(["text": .string(n), "matchType": .string("PHRASE")])])
        }
        if !creates.isEmpty {
            _ = try await ads.create("adGroupCriteria", creates, in: customer)
        }
        for k in enablePhrases {
            try await ads.update("adGroupCriteria", resourceName: k.resource, fields: ["status": .string("ENABLED")], in: customer)
        }
        for k in pause {
            try await ads.update("adGroupCriteria", resourceName: k.resource, fields: ["status": .string("PAUSED")], in: customer)
        }
        print("applied: \(addPhrases.count) added, \(enablePhrases.count) enabled, \(addNegatives.count) negatives, \(pause.count) paused.")
    }
}

enum AdsAdCommand: RunnableArgumentCommand {
    static let name = "ad"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("List an ad group's ads (id, status, strength, final URL), or pause/enable one by id. Prints the plan; --apply changes it."),
            arg("ad-group", as: String.self, help: "The ad group's name."),
            opt("campaign", as: String.self, arity: .required, help: "The campaign's name."),
            opt("customer", as: String.self, arity: .required, help: "The account, e.g. 123-456-7890."),
            opt("id", as: String.self, help: "The ad id to change."),
            opt("status", as: String.self, help: "paused or enabled."),
            flag("apply", negation: .none, help: "Make the change."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let customer = try GoogleAds.CustomerID(try invocation.require("customer", as: String.self))
        let ads = try await adsClient(invocation)
        let name = try invocation.require("ad-group", as: String.self)
        guard let group = try await adGroup(name, campaign: try invocation.require("campaign", as: String.self), in: customer, ads: ads) else { return }
        let rows = try await ads.search(
            "SELECT ad_group_ad.resource_name, ad_group_ad.ad.id, ad_group_ad.status, ad_group_ad.ad_strength, ad_group_ad.policy_summary.approval_status, ad_group_ad.ad.final_urls FROM ad_group_ad WHERE ad_group.resource_name = '\(group.resource)' AND ad_group_ad.status != REMOVED",
            in: customer
        )
        var target: (resource: String, status: String)?
        let wantedID = try invocation.value("id", as: String.self)
        for row in rows {
            let ad = row["adGroupAd"]
            let id = ad?["ad"]?["id"]?.string ?? ""
            let urls = ad?["ad"]?["finalUrls"]?.array?.compactMap(\.string).joined(separator: " ") ?? ""
            print("ad        \(id)  \(ad?["status"]?.string ?? "?")  \(ad?["adStrength"]?.string ?? "?")  \(ad?["policySummary"]?["approvalStatus"]?.string ?? "?")  \(urls)")
            if id == wantedID, let resource = ad?["resourceName"]?.string {
                target = (resource, ad?["status"]?.string ?? "?")
            }
        }
        guard let wantedID else { return }
        guard let target else {
            print("No ad \(wantedID) in \(name).")
            return
        }
        let status = try invocation.require("status", as: String.self).uppercased()
        guard ["PAUSED", "ENABLED"].contains(status) else { throw CLIFailure.invalidSwitch(status) }
        print("ad \(wantedID): \(target.status) -> \(status)")
        guard target.status != status else {
            print("nothing to change.")
            return
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        try await ads.update("adGroupAds", resourceName: target.resource, fields: ["status": .string(status)], in: customer)
        print("applied.")
    }
}
