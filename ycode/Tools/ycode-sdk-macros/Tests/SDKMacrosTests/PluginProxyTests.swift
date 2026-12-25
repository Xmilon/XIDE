import Foundation
import Testing
import YcodePluginProxy

@Suite struct PluginProxyTests {
    func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    func object(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }

    @Test func expansionsNameFoundation() throws {
        let linux = "FoundationEssentials.Predicate<Item>({ PredicateExpressions.FoundationEssentials::build_Arg($0) })"
        let answer = ModuleRename.rewrite(try json(["expandMacroResult": ["expandedSource": linux, "diagnostics": [Any]()]]),
                                          from: "FoundationEssentials", to: "Foundation")
        let body = try #require(try object(answer)["expandMacroResult"] as? [String: Any])
        #expect(body["expandedSource"] as? String == "Foundation.Predicate<Item>({ PredicateExpressions.Foundation::build_Arg($0) })")
        let attached = ModuleRename.rewrite(try json(["expandAttachedMacroResult": ["expandedSources": ["FoundationEssentials.X"], "diagnostics": [Any]()]]),
                                            from: "FoundationEssentials", to: "Foundation")
        #expect((try object(attached)["expandAttachedMacroResult"] as? [String: Any])?["expandedSources"] as? [String] == ["Foundation.X"])
    }

    @Test func otherAnswersPassUnchanged() throws {
        let load = try json(["loadPluginLibraryResult": ["loaded": true, "diagnostics": [Any]()]])
        #expect(ModuleRename.rewrite(load, from: "FoundationEssentials", to: "Foundation") == load)
        let capability = ModuleRename.plainCapability(try json(["getCapabilityResult": ["capability": ["protocolVersion": 8, "features": ["load-plugin-library"]]]]))
        let c = (try object(capability)["getCapabilityResult"] as? [String: Any])?["capability"] as? [String: Any]
        #expect(c?["protocolVersion"] as? Int == 8 && c?["features"] == nil)
    }

    @Test func messagesRoundTripThroughAPipe() throws {
        let pipe = Pipe()
        let message = try json(["getCapability": ["capability": ["protocolVersion": 8]]])
        #expect(PluginWire.writeMessage(pipe.fileHandleForWriting, message))
        try pipe.fileHandleForWriting.close()
        #expect(PluginWire.readMessage(pipe.fileHandleForReading) == message)
        #expect(PluginWire.readMessage(pipe.fileHandleForReading) == nil)
        #expect(PluginWire.kind(message) == "getCapability")
    }

    @Test func theToolchainIsFoundNextToTheCompiler() {
        let found = ToolchainPlugins.locate(library: "libFoundationMacros.so", environment: [:],
                                            compiler: "/opt/swift/usr/bin/swift-frontend")
        #expect(found == ToolchainPlugins(server: "/opt/swift/usr/bin/swift-plugin-server",
                                          library: "/opt/swift/usr/lib/swift/host/plugins/libFoundationMacros.so"))
        #expect(ToolchainPlugins.locate(library: "x", environment: [:], compiler: nil) == nil)
    }
}
