import Arguments
import Foundation
import Google
import GoogleAds

enum AdsCommand: ArgumentCommand {
    static let name = "ads"

    static var children: [ArgumentCommandType] {
        [AdsCustomersCommand.self, AdsLinkCommand.self, AdsQueryCommand.self, AdsConversionActionCommand.self, AdsCampaignCommand.self, AdsNegativeKeywordsCommand.self]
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
