import Foundation
import Testing
@testable import YcodeIDECore
@testable import YcodeIDEShell

/// The Linux shell's New Project sheet model (`templates.md` § Ycode
/// implementation): template step, options, save step, Create and open.
@MainActor
@Suite struct NewProjectShellTests {
    @Test func templateOptionsSaveAndOpen() throws {
        let suite = "ycode-shell-newproject-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-shell-np-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = ShellAppModel(recentProjects: RecentProjects(defaults: defaults))
        app.newProjectDefaults = defaults
        #expect(app.isEnabled(.newProject))
        app.perform(.newProject)
        let m = try #require(app.newProject)
        // P-187: File ▸ New ▸ Project… shows the compact picker first.
        #expect(m.step == .picker)
        app.chooseNewProjectRow(NewProjectPicker.chooseTemplateIndex)
        #expect(m.step == .template && m.heading == "Choose a template for your new project:")
        #if os(macOS)
        let tab = "macOS", tool = "macos.command-line-tool", opened = "Shell Tool/Shell Tool.xcodeproj", source = "Shell Tool/Shell Tool/main.swift"
        #else
        let tab = "My Computer", tool = "computer.command-line-tool", opened = "/Shell Tool", source = "Shell Tool/Sources/Shell_Tool/main.swift"
        #expect(m.flow.tabs == ["iOS", tab] && m.flow.selected?.id == "ios.iphone-app")
        #endif
        m.setPlatform(tab)
        m.select(tool)
        #expect(m.isNextEnabled)
        m.next()
        #expect(m.step == .options && !m.isNextEnabled)
        m.setOption(TemplateOptionID.productName, "Shell Tool")
        m.setOption(TemplateOptionID.organizationIdentifier, "org.ycode.shell")
        #expect(m.flow.form.bundleIdentifier == "org.ycode.shell.Shell-Tool")
        m.next()
        #expect(m.step == .save && m.saveAs == "Shell Tool" && m.nextTitle == "Create")
        m.location = dir.path
        m.createGitRepository = false
        let created = try #require(app.createNewProject())
        #expect(app.newProject == nil)
        #expect(created.openURL.path.hasSuffix(opened))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(source).path))
        #expect(app.workspace != nil)
        // Remembered: the tab, the template and the save folder.
        let again = NewProjectShellModel(defaults: defaults)
        #expect(again.flow.platform == tab && again.flow.selected?.id == tool && again.location == dir.path)
        #expect(!again.createGitRepository)
        // Package… starts at the packages.
        app.showNewProject(row: 2)
        #expect(app.newProject?.flow.selected?.id == "package.library")
        app.cancelNewProject()
        #expect(app.newProject == nil)
    }
}
