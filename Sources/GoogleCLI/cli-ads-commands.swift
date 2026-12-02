import Arguments
import Foundation
import Google
import GoogleAds

enum AdsCommand: ArgumentCommand {
    static let name = "ads"

    static var children: [ArgumentCommandType] {
        [AdsCustomersCommand.self, AdsLinkCommand.self, AdsQueryCommand.self]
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
