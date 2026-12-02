import Arguments
import Foundation
import Google
import GoogleTagManager

enum TagManagerCommand: ArgumentCommand {
    static let name = "gtm"

    static var children: [ArgumentCommandType] {
        [TagManagerContainersCommand.self, TagManagerLiveCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Google Tag Manager, read-only. Needs the `tagmanager` scope.")]
    }
}

private func tagManager(_ invocation: ParsedInvocation) async throws -> GoogleTagManager.Client {
    let profile = try Profile(invocation)
    return GoogleTagManager.Client(profile.client(try await profile.authorizer()))
}

enum TagManagerContainersCommand: RunnableArgumentCommand {
    static let name = "containers"

    static func components() throws -> [CommandComponentLowerable] {
        [about("List the containers the profile's login can see.")] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let containers = try await tagManager(invocation).containers()
        printTable(["CONTAINER", "PUBLIC ID", "PATH"], containers.map { [$0.name, $0.publicId, $0.path] })
    }
}

enum TagManagerLiveCommand: RunnableArgumentCommand {
    static let name = "live"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Show the published version of a container: every tag with what it sends and when it fires, every trigger with its conditions, and the custom variables."),
            arg("container", as: String.self, help: "The public id, e.g. GTM-XXXXXXX."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let publicID = try invocation.require("container", as: String.self)
        let client = try await tagManager(invocation)
        guard let container = try await client.container(publicID: publicID) else {
            print("No container \(publicID) is visible to this login. `google gtm containers` lists the visible ones.")
            return
        }
        let live = try await client.liveVersion(of: container)
        let triggers = Dictionary((live.trigger ?? []).map { ($0.triggerId, $0) }, uniquingKeysWith: { first, _ in first })
        func triggerNames(_ ids: [String]?) -> String {
            (ids ?? []).map { triggers[$0]?.name ?? builtInTrigger($0) }.joined(separator: ", ")
        }

        print("container \(container.name) (\(container.publicId)), live version \(live.containerVersionId ?? "?") \(live.name ?? "")")
        print("\nTAGS")
        for tag in (live.tag ?? []).sorted(by: { $0.name < $1.name }) {
            print("- \(tag.name) [\(tag.type)]\(tag.paused == true ? " PAUSED" : "")")
            for parameter in tag.parameter ?? [] {
                print("    \(parameter.key ?? "?"): \(parameter.summary)")
            }
            print("    fires on: \(triggerNames(tag.firingTriggerId))")
            if let blocking = tag.blockingTriggerId, !blocking.isEmpty {
                print("    blocked by: \(triggerNames(blocking))")
            }
        }
        print("\nTRIGGERS")
        for trigger in (live.trigger ?? []).sorted(by: { $0.name < $1.name }) {
            print("- \(trigger.name) [\(trigger.type)] id \(trigger.triggerId)")
            for condition in (trigger.customEventFilter ?? []) + (trigger.filter ?? []) + (trigger.autoEventFilter ?? []) {
                print("    when \(condition.summary)")
            }
        }
        if let variables = live.variable, !variables.isEmpty {
            print("\nVARIABLES")
            for variable in variables.sorted(by: { $0.name < $1.name }) {
                let parameters = (variable.parameter ?? []).map { "\($0.key ?? "?")=\($0.summary)" }.joined(separator: ", ")
                print("- \(variable.name) [\(variable.type)] \(parameters)")
            }
        }
    }

    /// GTM's built-in trigger ids.
    static func builtInTrigger(_ id: String) -> String {
        switch id {
        case "2147479553": return "All Pages (built-in)"
        case "2147479572": return "Consent Initialization (built-in)"
        case "2147479573": return "Initialization (built-in)"
        default: return "trigger \(id)"
        }
    }
}
