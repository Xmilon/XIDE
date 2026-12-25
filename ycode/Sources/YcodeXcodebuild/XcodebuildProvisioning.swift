import Foundation
import YcodeCodeSigner
import YcodeProvisioning
import YcodeSubprocess

/// `-allowProvisioningUpdates` and the App Store Connect key options
/// (`specs/ide/automatic-provisioning.md` §Command line): before a build,
/// archive or test build, every target that signs automatically and needs
/// a profile its installed identities and profiles cannot give gets one
/// from the account (`AutomaticSigning`). The account is the key the
/// options name, else the Settings ▸ Accounts account that reaches the
/// target's team. Without `-allowProvisioningUpdates` such a target fails
/// with the "Automatic signing is disabled" error. The step's lines go to
/// the build log; `YCODE_PROVISIONING_TRANSPORT=dry-run` prints the requests
/// instead of sending them.
enum XcodebuildProvisioning {
    static let keyPath = "-authenticationKeyPath"
    static let keyID = "-authenticationKeyID"
    static let issuerID = "-authenticationKeyIssuerID"

    /// The key the options name, checked; nil when none is named.
    static func key(_ inv: Invocation, cwd: String) throws(XcodebuildFailure) -> AppStoreConnectKey? {
        let path = inv.value(keyPath), id = inv.value(keyID), issuer = inv.value(issuerID)
        if path == nil && id == nil && issuer == nil { return nil }
        guard let path, let id, let issuer else {
            throw XcodebuildFailure("\(keyPath), \(keyID) and \(issuerID) must be passed together.", exitCode: ExitCode.usage)
        }
        let url = path.isAbsolutePath ? URL(fileURLWithPath: path) : URL(fileURLWithPath: cwd).appendingPathComponent(path)
        let key = AppStoreConnectKey(keyID: id, issuerID: issuer, keyFile: url)
        do { try key.validate() } catch {
            throw XcodebuildFailure("The App Store Connect key is not usable: \(error)", exitCode: ExitCode.usage)
        }
        return key
    }

    static let provisioningActions: Set<BuildAction> = [.build, .buildForTesting, .test, .archive, .install, .analyze]

    /// Runs the step for the plan's targets. Throws when a target cannot be provisioned.
    static func preflight(_ inv: Invocation, plan: Plan, action: BuildAction, context ctx: XcodebuildContext) throws(XcodebuildFailure) {
        guard provisioningActions.contains(action) else { return }
        let all: [[String: String]]
        do {
            all = try ShowBuildSettings.provider(ctx).settings(container: plan.container, targets: plan.targets, parameters: plan.parameters(action: action))
        } catch {
            return // The build reports settings it cannot resolve.
        }
        let targets = all.map { AutomaticSigning.Target(settings: $0) }.filter(\.wantsProvisioning)
        guard !targets.isEmpty else { return }
        let key = try key(inv, cwd: ctx.cwd)
        let allow = inv.has("-allowProvisioningUpdates")
        // Without the flag the build goes on unchanged: signing reports a missing profile (signing.md §7).
        guard allow else { return }
        let console = ctx.console
        for target in targets {
            let team = target.settings["DEVELOPMENT_TEAM"] ?? ""
            let service: (any ProvisioningService)? = key.map {
                AppStoreConnectProvisioning(key: $0, transport: ProvisioningNetwork.transport(environment: ctx.environment), teamID: team)
            } ?? ProvisioningAccounts.service(forTeam: team, environment: ctx.environment)
            let outcome = AutomaticSigning.runBlocking(target, allowUpdates: allow, service: service, tool: "ycodebuild",
                                                       keyring: UserProvisioningKeyring(store: .user(environment: ctx.environment)),
                                                       profilesDirectory: AutomaticProvisioner.defaultProfilesDirectory(environment: ctx.environment),
                                                       signing: .userWithStore(environment: ctx.environment))
            guard outcome.status == .provisioned || outcome.status == .failed else { continue }
            if !inv.quiet {
                for line in outcome.logLines { console.out(line) }
                console.out()
            }
            if outcome.status == .failed {
                let issues = outcome.issues.map(\.message)
                var failure = XcodebuildFailure(issues.first ?? ProvisioningTexts.noAccounts, exitCode: ExitCode.dataError)
                failure.messages = issues.isEmpty ? failure.messages : issues
                throw failure
            }
        }
    }
}
