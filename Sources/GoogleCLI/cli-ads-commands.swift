import Arguments
import Foundation
import Google
import GoogleAds

enum AdsCommand: ArgumentCommand {
    static let name = "ads"

    static var children: [ArgumentCommandType] {
        [AdsCustomersCommand.self, AdsLinkCommand.self]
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
