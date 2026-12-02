import Arguments
import Foundation
import Google
import GoogleTagManager

enum TagManagerCommand: ArgumentCommand {
    static let name = "gtm"

    static var children: [ArgumentCommandType] {
        [TagManagerContainersCommand.self, TagManagerLiveCommand.self, TagManagerRestrictHostCommand.self, TagManagerPublishCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Google Tag Manager, read-only. Needs the `tagmanager` scope.")]
    }
}

private func tagManagerClient(_ invocation: ParsedInvocation) async throws -> GoogleTagManager.Client {
    try await tagManager(invocation)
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

/// Keeps Google tags to the production host: a blocking trigger on every GA4
/// tag for any other hostname (dev, mail), and the conversion linker's domains
/// set to the production ones. Plans by default; --apply makes a new,
/// unpublished container version.
enum TagManagerRestrictHostCommand: RunnableArgumentCommand {
    static let name = "restrict-host"
    static let triggerName = "Block - not production host"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Let the GA4 tags of a container send only from the production host: adds a blocking trigger (any event on another hostname) to every GA4 tag and sets the conversion linker's domains. Prints the plan; --apply creates a new container version (not published; `google gtm publish` does that)."),
            arg("container", as: String.self, help: "The public id, e.g. GTM-XXXXXXX."),
            opt("host-regex", as: String.self, arity: .required, help: "Production hostnames as a regular expression, e.g. ^(www\\.)?example\\.nl$."),
            opt("linker-domains", as: String.self, help: "Comma-separated domains for the conversion linker; unchanged when absent."),
            flag("apply", negation: .none, help: "Make the changes as a new container version."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let publicID = try invocation.require("container", as: String.self)
        let hostRegex = try invocation.require("host-regex", as: String.self)
        _ = try NSRegularExpression(pattern: hostRegex)
        let linkerDomains = try invocation.value("linker-domains", as: String.self)
        let client = try await tagManagerClient(invocation)
        guard let container = try await client.container(publicID: publicID) else {
            print("No container \(publicID) is visible to this login.")
            return
        }
        let live = try await client.liveVersion(of: container)

        let googleTags = (live.tag ?? []).filter { ["googtag", "gaawe", "gaawc"].contains($0.type) }
        let alreadyBlocked = (live.trigger ?? []).first { $0.name == triggerName }
        for tag in googleTags {
            let blocked = alreadyBlocked.map { (tag.blockingTriggerId ?? []).contains($0.triggerId) } ?? false
            print(blocked ? "keep      \(tag.name): already blocked off other hosts" : "block     \(tag.name) [\(tag.type)] on hosts not matching \(hostRegex)")
        }
        let linker = (live.tag ?? []).first { $0.type == "gclidw" }
        if let linkerDomains, let linker {
            let current = (linker.parameter ?? []).first { $0.key == "linkerDomains" }?.summary ?? ""
            print(current == linkerDomains ? "keep      \(linker.name): domains \(current)" : "linker    \(linker.name): domains \(current) -> \(linkerDomains)")
        }

        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply to create a container version (nothing goes live until `google gtm publish`).")
            return
        }

        // GTM names allow no ":".
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(16).replacingOccurrences(of: ":", with: "")
        let workspace = try await client.createWorkspace(in: container, name: "google-cli restrict-host \(stamp)")
        try await client.enableBuiltInVariable("pageHostname", in: workspace)

        var triggers = try await client.workspaceTriggers(workspace)
        var blockingID = triggers.first { $0["name"]?.string == triggerName }?["triggerId"]?.string
        if blockingID == nil {
            let created = try await client.createTrigger(
                .object([
                    "name": .string(triggerName),
                    "type": .string("customEvent"),
                    "customEventFilter": .array([GoogleTagManager.condition("matchRegex", "{{_event}}", ".*")]),
                    "filter": .array([GoogleTagManager.condition("matchRegex", "{{Page Hostname}}", hostRegex, negate: true)]),
                ]),
                in: workspace
            )
            blockingID = created["triggerId"]?.string
            triggers.append(created)
        }
        guard let blockingID else {
            throw Google.Failure.invalidResponse
        }

        for var tag in try await client.workspaceTags(workspace) {
            let type = tag["type"]?.string ?? ""
            var changed = false
            if ["googtag", "gaawe", "gaawc"].contains(type) {
                var blocking = tag["blockingTriggerId"]?.array ?? []
                if !blocking.contains(.string(blockingID)) {
                    blocking.append(.string(blockingID))
                    tag["blockingTriggerId"] = .array(blocking)
                    changed = true
                }
            }
            if type == "gclidw", let linkerDomains {
                var parameters = tag["parameter"]?.array ?? []
                if let index = parameters.firstIndex(where: { $0["key"]?.string == "linkerDomains" }) {
                    if parameters[index]["value"]?.string != linkerDomains {
                        parameters[index]["value"] = .string(linkerDomains)
                        changed = true
                    }
                } else {
                    parameters.append(.parameter("linkerDomains", linkerDomains))
                    changed = true
                }
                tag["parameter"] = .array(parameters)
            }
            if changed {
                try await client.updateTag(tag)
                print("changed   \(tag["name"]?.string ?? "?")")
            }
        }

        let version = try await client.createVersion(
            from: workspace,
            name: "Production host only",
            notes: "google-cli restrict-host: GA4 tags blocked on hosts not matching \(hostRegex)" + (linkerDomains.map { "; conversion linker domains \($0)" } ?? "")
        )
        print("version   \(version.id) created, not published. Publish with: google gtm publish \(publicID) \(version.id)")
    }
}

enum TagManagerPublishCommand: RunnableArgumentCommand {
    static let name = "publish"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Publish a container version: it goes live on the site. The previous live version stays in GTM's history for a rollback (publish it again)."),
            arg("container", as: String.self, help: "The public id, e.g. GTM-XXXXXXX."),
            arg("version", as: String.self, help: "The container version id."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let publicID = try invocation.require("container", as: String.self)
        let version = try invocation.require("version", as: String.self)
        guard !version.isEmpty, version.allSatisfy(\.isNumber) else {
            throw CLIFailure.invalidSwitch(version)
        }
        let client = try await tagManagerClient(invocation)
        guard let container = try await client.container(publicID: publicID) else {
            print("No container \(publicID) is visible to this login.")
            return
        }
        let previous = try await client.liveVersion(of: container).containerVersionId ?? "?"
        try await client.publish(versionPath: "\(container.path)/versions/\(version)")
        let now = try await client.liveVersion(of: container).containerVersionId ?? "?"
        print("published \(publicID): live version \(previous) -> \(now). Roll back with: google gtm publish \(publicID) \(previous)")
    }
}
