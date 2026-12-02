import Arguments
import Foundation
import Google
import GoogleAnalytics

enum AnalyticsCommand: ArgumentCommand {
    static let name = "ga4"

    static var children: [ArgumentCommandType] {
        [AnalyticsPropertiesCommand.self]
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
