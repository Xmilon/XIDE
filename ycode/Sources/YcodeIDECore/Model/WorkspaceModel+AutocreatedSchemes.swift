import Foundation
import YcodeProject
import YcodeWorkspace
import YcodeSubprocess

// Autocreated schemes (parity inventory P-108; `specs/ide/schemes.md`
// §Autocreated schemes). With Manage Schemes ▸ Autocreate schemes on (the
// default), every buildable target without a scheme has one, named like
// the target and shared, built from the target's defaults
// (`SchemeAutocreation`). Such a scheme has no file until the user changes
// it; then only that scheme is written.

extension WorkspaceModel {
    /// The scheme the editor opens for `name`: its file, else the scheme
    /// autocreated for the target of that name.
    public func schemeForEditing(named name: String?) -> Scheme? {
        guard let name else { return nil }
        if let s = loadSchemes().first(where: { $0.name == name }) { return s }
        return autocreatedSchemes().first { $0.name == name }
    }

    /// The schemes Manage Schemes lists: the files, then the autocreated
    /// schemes, by name.
    public func schemesForManaging(user: String = NSUserName()) -> [Scheme] {
        (schemeContainers.flatMap { Scheme.discover(in: $0, user: user) } + autocreatedSchemes(user: user)).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// One scheme per buildable target that has no scheme, in each project
    /// of the workspace, not yet on disk: each has the URL of the shared
    /// scheme file it is written to once changed. None while Autocreate
    /// schemes is off.
    public func autocreatedSchemes(user: String = NSUserName()) -> [Scheme] {
        guard kind != .package, WorkspaceSchemeSettings.autocreates(self) else { return [] }
        let files = schemeContainers.flatMap { Scheme.discover(in: $0, user: user) }
        var names = Set(files.map(\.name))
        var out: [Scheme] = []
        for container in schemeContainers {
            guard let proj = projects[container.path] else { continue }
            for s in SchemeAutocreation.schemes(container: container, proj: proj, existing: files) where names.insert(s.name).inserted {
                out.append(s)
            }
        }
        return out
    }

    /// After a new scheme file (New Scheme, Import, Duplicate): writes the
    /// autocreated schemes of `before` that the new file took the place of
    /// (it is made for the same target), so no listed scheme goes away.
    public func keepAutocreatedSchemes(_ before: [Scheme], user: String = NSUserName()) {
        let now = Set(autocreatedSchemes(user: user).map(\.name))
        for s in before where !now.contains(s.name) {
            if let url = s.url, !FileManager.default.fileExists(atPath: url.path) { _ = try? s.save() }
        }
    }

    /// Every scheme in the order Manage Schemes and the toolbar list them:
    /// by `orderHint` in the user's `xcschememanagement.plist`, then by
    /// name; autocreated schemes included.
    public func orderedSchemes(user: String = NSUserName()) -> [Scheme] {
        let all = schemesForManaging(user: user)
        let order = Dictionary(all.map { ($0.name, Self.schemeState($0, user: user).order ?? Int.max) }, uniquingKeysWith: min)
        return all.sorted { a, b in
            let (x, y) = (order[a.name] ?? .max, order[b.name] ?? .max)
            return x != y ? x < y : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The names the toolbar's scheme menu lists: `orderedSchemes` less
    /// the ones whose Show is off.
    public func shownSchemeNames(user: String = NSUserName()) -> [String] {
        orderedSchemes(user: user).filter { Self.schemeState($0, user: user).isShown }.map(\.name)
    }

    /// The `.xcodeproj`/`.xcworkspace` a scheme file is (or would be) in.
    public static func schemeContainer(of s: Scheme) -> URL? {
        var u = s.url
        while let cur = u, !["xcodeproj", "xcworkspace"].contains(cur.pathExtension), !cur.isRootFolder { u = cur.deletingLastPathComponent() }
        return u.flatMap { ["xcodeproj", "xcworkspace"].contains($0.pathExtension) ? $0 : nil }
    }

    /// A scheme's Show and order hint (absent: shown, no hint).
    public static func schemeState(_ s: Scheme, user: String = NSUserName()) -> (isShown: Bool, order: Int?) {
        guard let c = schemeContainer(of: s) else { return (true, nil) }
        return SchemeManagementFile.state(SchemeManagementFile.read(SchemeManagementFile.url(container: c, user: user)), name: s.name, shared: s.isShared)
    }

    static func isTestBundle(_ t: PBXObject) -> Bool { SchemeAutocreation.isTestBundle(t) }

    static func buildable(_ t: PBXObject, _ proj: PBXProj, _ containerName: String) -> Scheme.BuildableReference {
        SchemeAutocreation.reference(t, in: proj, containerName: containerName)
    }

    /// The scheme autocreated for a target (`SchemeAutocreation.scheme`).
    static func autocreatedScheme(for t: PBXObject, in proj: PBXProj, containerName: String) -> Scheme? {
        SchemeAutocreation.scheme(for: t, in: proj, containerName: containerName)
    }
}
