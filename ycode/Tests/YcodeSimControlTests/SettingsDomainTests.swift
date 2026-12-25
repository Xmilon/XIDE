import Foundation
import Testing
@testable import YcodeSimControl

@Test func anInstalledXideTakesOverTheSettingsOfYcodeIde() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xide-domain-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let env = ["XDG_CONFIG_HOME": dir.path], old = dir.appendingPathComponent("ycode-ide.plist"), new = dir.appendingPathComponent("xide.plist")
    try Data("old".utf8).write(to: old)
    #if !os(macOS)
    #expect(SimHostStore.ideDomain(environment: env) == "ycode-ide")
    #endif
    SimHostStore.adoptSettings(executable: "ycode-ide", environment: env) // a build folder's: nothing moves
    #expect(!FileManager.default.fileExists(atPath: new.path))
    SimHostStore.adoptSettings(executable: "xide", environment: env)
    #expect(try Data(contentsOf: new) == Data("old".utf8))
    try Data("newer".utf8).write(to: new)
    SimHostStore.adoptSettings(executable: "xide", environment: env)
    #expect(try Data(contentsOf: new) == Data("newer".utf8))
    #if !os(macOS)
    #expect(SimHostStore.ideDomain(environment: env) == "xide")
    #endif
}
