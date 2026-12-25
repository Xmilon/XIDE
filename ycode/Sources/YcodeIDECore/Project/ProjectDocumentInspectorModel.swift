import Foundation
import YcodePlist
import YcodeProject
import YcodeSubprocess

// P-090: the File inspector of a project document (the project selected in
// the navigator, or its .xcodeproj): Identity and Type (Name, Location
// "Absolute", "Containing directory", Full Path, Working Copy, Relative
// Path), Project Document (Compatibility, Minimize Project References,
// Strictly Validate, Organization, Class Prefix) and Text Settings
// (`reference-ui-3.md` §1.13). UI-free: both IDEs draw it.

public enum ProjectDocumentInspectorModel {
    /// The sections in order.
    public static let sectionTitles = ["Identity and Type", "Project Document", "Text Settings"]
    /// Project Document's rows in order: (label, kind).
    public static let projectDocumentRows: [(label: String, kind: String)] = [
        ("Compatibility", "popUp"), ("Encoding", "checkbox:Minimize Project References"),
        ("Decoding", "checkbox:Strictly Validate"), ("Organization", "text"), ("Class Prefix", "text"),
    ]
    /// The Compatibility menu (`workflows-observed.md` §4): these titles,
    /// oldest first, with no separators. "Xcode 16.3", "Xcode 26.3" and
    /// "Xcode 27.0" are listed but disabled: what they write is not
    /// specified yet (`specs/formats/pbxproj.md` stops at Xcode 16.0).
    public static let compatibilityMenuTitles = ["Xcode 12.0", "Xcode 13.0", "Xcode 14.0", "Xcode 15.0", "Xcode 15.3", "Xcode 16.0",
                                                 "Xcode 16.3", "Xcode 26.3", "Xcode 27.0"]

    /// One Compatibility menu item.
    public struct CompatibilityItem: Equatable, Sendable {
        public var title: String
        public var enabled: Bool
        public var checked: Bool
    }

    /// The Compatibility menu for a project at `current`: the reference's
    /// titles, the current one checked. A project at an older choice the
    /// menu does not list ("Xcode 11.4") shows it first so it stays shown.
    public static func compatibilityMenu(current: String) -> [CompatibilityItem] {
        let known = Set(ProjectEditorModel.compatibilityVersions.map(\.title))
        let titles = (compatibilityMenuTitles.contains(current) ? [] : [current]) + compatibilityMenuTitles
        return titles.map { CompatibilityItem(title: $0, enabled: known.contains($0), checked: $0 == current) }
    }

    /// The Location pop-up's only (disabled) item for a project.
    public static let locationTitle = "Absolute"
    public static let containingDirectoryCaption = "Containing directory"

    /// Identity rows of a project document: Name, Location, the caption,
    /// Full Path, and (in a repository) Working Copy and Relative Path.
    public struct Identity: Equatable, Sendable {
        public var name: String
        public var location: String
        public var caption: String
        public var fullPath: String
        public var workingCopy: String?
        public var relativePath: String?
    }

    /// The identity of `xcodeproj`, with the working copy's name and the
    /// path relative to it when the project is in a git repository.
    public static func identity(of xcodeproj: URL, repositoryRoot: URL? = nil) -> Identity {
        let root = repositoryRoot ?? findRepositoryRoot(from: xcodeproj.deletingLastPathComponent())
        var rel: String?
        if let root {
            let base = root.standardizedFileURL.path + "/"
            let path = xcodeproj.standardizedFileURL.path
            if path.hasPrefix(base) { rel = String(path.dropFirst(base.count)) }
        }
        return Identity(name: xcodeproj.lastPathComponent, location: locationTitle, caption: containingDirectoryCaption,
                        fullPath: xcodeproj.path, workingCopy: rel == nil ? nil : root?.lastPathComponent, relativePath: rel)
    }

    /// The closest folder upwards that holds `.git`.
    public static func findRepositoryRoot(from dir: URL) -> URL? {
        var d = dir.standardizedFileURL
        while !d.isRootFolder && !d.path.isEmpty {
            if FileManager.default.fileExists(atPath: d.appendingPathComponent(".git").path) { return d }
            d.deleteLastPathComponent()
        }
        return nil
    }

    /// Reads the Project Document section from `xcodeproj`.
    public static func section(of xcodeproj: URL) -> ProjectEditorModel.ProjectDocumentSection? {
        guard let text = try? String(contentsOf: xcodeproj.appendingPathComponent("project.pbxproj"), encoding: .utf8),
              let proj = try? PBXProj(parsing: text) else { return nil }
        return ProjectEditorModel(proj: proj, xcodeprojURL: xcodeproj).projectDocumentSection
    }

    /// Applies an edit to the project file and writes it back when it
    /// changed (untouched objects keep their bytes).
    public static func edit(_ xcodeproj: URL, _ change: (inout ProjectEditorModel) -> Void) throws {
        let file = xcodeproj.appendingPathComponent("project.pbxproj")
        let text = try String(contentsOf: file, encoding: .utf8)
        var model = ProjectEditorModel(proj: try PBXProj(parsing: text), xcodeprojURL: xcodeproj)
        change(&model)
        let out = model.proj.serialized(projectName: model.projectName)
        if out != text { try out.write(to: file, atomically: true, encoding: .utf8) }
    }
}

extension ProjectEditorModel {
    /// Organization: the project attribute `ORGANIZATIONNAME` (empty removes it).
    public mutating func setOrganization(_ name: String) { setProjectAttribute("ORGANIZATIONNAME", name) }

    /// Class Prefix: the project attribute `CLASSPREFIX` (empty removes it).
    public mutating func setClassPrefix(_ prefix: String) { setProjectAttribute("CLASSPREFIX", prefix) }

    mutating func setProjectAttribute(_ key: String, _ value: String) {
        guard var p = proj.project else { return }
        let v = value.trimmingCharacters(in: .whitespaces)
        var attrs = p["attributes"]?.dictionary ?? PlistDictionary()
        guard attrs[key]?.string != (v.isEmpty ? nil : v) else { return }
        attrs[key] = v.isEmpty ? nil : .string(v)
        p["attributes"] = attrs.isEmpty && p["attributes"] == nil ? nil : .dictionary(attrs)
        proj[p.id] = p
    }
}
