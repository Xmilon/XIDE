// swift-tools-version: 6.1
import Foundation
import PackageDescription

let package = Package(
    name: "Ycode",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "YcodePlist", targets: ["YcodePlist"]),
        .library(name: "YcodeProject", targets: ["YcodeProject"]),
        .library(name: "YcodeWorkspace", targets: ["YcodeWorkspace"]),
        .library(name: "YcodeSettings", targets: ["YcodeSettings"]),
        .library(name: "YcodeMachO", targets: ["YcodeMachO"]),
        .library(name: "YcodeDarwinABI", targets: ["YcodeDarwinABI"]),
        .library(name: "YcodeDarwinKernel", targets: ["YcodeDarwinKernel"]),
        .library(name: "YcodeXPC", targets: ["YcodeXPC"]),
        .library(name: "YcodeSimFeatures", targets: ["YcodeSimFeatures"]),
        .executable(name: "ycode-simd", targets: ["ycode-simd"]),
        .executable(name: "ycode", targets: ["ycode"]),
        .library(name: "YcodeBuild", targets: ["YcodeBuild"]),
        .library(name: "YcodeDebug", targets: ["YcodeDebug"]),
        .library(name: "YcodeLanguage", targets: ["YcodeLanguage"]),
        .library(name: "YcodeSubprocess", targets: ["YcodeSubprocess"]),
        .library(name: "YcodeAssistant", targets: ["YcodeAssistant"]),
        .library(name: "YcodeCompletion", targets: ["YcodeCompletion"]),
        // Gauge, the profiler (specs/ide/profiler.md): trace format, analysis, Linux recording
        .library(name: "YcodeProfiler", targets: ["YcodeProfiler"]),
        // Gauge's in-process sampler for Linux processes (LD_PRELOAD; profiler.md §3.2)
        .library(name: "YcodeGaugeAgent", type: .dynamic, targets: ["CYcodeGaugeAgent"]),
        .library(name: "YcodePreviews", targets: ["YcodePreviews"]),
    ],
    targets: [
        .target(name: "YcodePlist"),
        .target(name: "YcodeProject", dependencies: ["YcodePlist", "YcodeSubprocess"]),
        .target(name: "YcodeWorkspace", dependencies: ["YcodeProject", "YcodeSubprocess"]),
        .target(name: "YcodeSettings", dependencies: ["YcodeProject", "YcodeSubprocess"]),
        .target(name: "YcodeMachO"),
        // Gauge (specs/ide/profiler.md)
        .target(name: "CYcodeGauge"),
        .target(name: "CYcodeGaugeAgent"),
        .target(name: "YcodeProfiler", dependencies: ["YcodeMachO", "CYcodeGauge", "YcodeSubprocess"]),
        .testTarget(name: "YcodeProfilerTests", dependencies: ["YcodeProfiler", "YcodeMachO"]),
        // Simulator stage 2 (specs/simulator/vm-shim-protocol.md)
        .target(name: "YcodeDarwinABI"),
        .target(name: "YcodeDarwinKernel", dependencies: ["YcodeDarwinABI"]),
        .target(name: "YcodeXPC"),
        // Host services the VMM offers the guest (stage 7: IOSurface)
        .target(name: "YcodeHostServices", dependencies: ["YcodeDarwinABI", "YcodeDarwinKernel", "YcodeXPC", "CYcodeCamera", "YcodeDisplayStream"]),
        // The host camera layer's V4L2 access, JPEG decoder and pixel conversion (specs/simulator/camera-host.md)
        .target(name: "CYcodeCamera", linkerSettings: [.linkedLibrary("m", .when(platforms: [.linux]))]),
        // Stage 8a (specs/simulator/stage8-contract.md §5): the Metal host service and its Vulkan back end
        .target(name: "YcodeMetalHost", dependencies: ["YcodeXPC", "YcodeDarwinKernel"]),
        .target(name: "CVulkan"),
        .target(name: "YcodeVulkan", dependencies: ["CVulkan", "YcodeMetalHost"], exclude: ["shaders"]),
        .target(name: "CKVM"),
        .target(name: "YcodeHypervisor", dependencies: ["CKVM", "YcodeDarwinABI"]),
        // The live display stream and viewer input (specs/simulator/display-stream.md)
        .target(name: "CYcodeCodec", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        // Low-latency H.264 through NVIDIA's NVENC / NVDEC, opened at run time (display-stream.md §14)
        .target(name: "CYcodeVideo", exclude: ["nvheaders/ffnvcodec/README.md"], cSettings: [.headerSearchPath("nvheaders")], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        .target(name: "YcodeDisplayStream"),
        // The simulator's settings features (specs/simulator/simulator-features.md, "Ycode implementation")
        .target(name: "YcodeSimFeatures"),
        .testTarget(name: "YcodeSimFeaturesTests", dependencies: ["YcodeSimFeatures"]),
        // Shut-down edits of a device's HealthKit store: grants and seeded samples (specs/simulator/health-simulation.md, "Ycode implementation")
        .systemLibrary(name: "CSQLite"),
        .target(name: "YcodeHealthStore", dependencies: ["CSQLite", "YcodeSimFeatures"]),
        .testTarget(name: "YcodeHealthStoreTests", dependencies: ["YcodeHealthStore", "YcodeSimFeatures"]),
        // The device windows' model: frames, zoom, the hub's sidebar, commands (specs/ide/device-hub.md, "Ycode implementation")
        .target(name: "YcodeDeviceModel"),
        .testTarget(name: "YcodeDeviceModelTests", dependencies: ["YcodeDeviceModel"]),
        .executableTarget(name: "ycode-simd", dependencies: ["YcodeRelease", "YcodeHypervisor", "YcodeDarwinABI", "YcodeDarwinKernel", "YcodeMachO", "YcodeXPC", "YcodeHostServices", "YcodeMetalHost", "YcodeVulkan", "YcodeDisplayStream", "CYcodeCodec", "CYcodeVideo", "YcodeSimFeatures", "YcodeHealthStore", "YcodeProfiler", "YcodeDebug", "YcodeXRReprojection"]),
        .executableTarget(name: "ycode", dependencies: ["YcodeRelease", "YcodePlist", "YcodeProject", "YcodeWorkspace", "YcodeSettings", "YcodeMachO", "YcodeBuild", "YcodeDebug", "YcodePreviews", "YcodeProfiler", "YcodeBuildServer", "YcodeXcodebuild", "YcodeAssetCatalog", "YcodeIDECore", "YcodeStrings", "YcodeSimLink", "YcodeCompletion"]),
        // IDE (specs/ide/): build engines and the debug-adapter client
        // Subprocess runs and the debug-build main-thread guard.
        .target(name: "YcodeSubprocess"),
        .testTarget(name: "YcodeSubprocessTests", dependencies: ["YcodeSubprocess"]),
        // The coding assistant's model providers, conversations and prompts (specs/ide/coding-assistant.md)
        .target(name: "YcodeAssistant", dependencies: ["YcodeSubprocess"]),
        .testTarget(name: "YcodeAssistantTests", dependencies: ["YcodeAssistant", "YcodeSubprocess"]),
        // Predictive code completion: context, backends (Ollama, llama-server, OpenAI-compatible), shaping, the editor session (specs/ide/predictive-completion.md)
        .target(name: "YcodeCompletion", dependencies: ["YcodeAssistant"]),
        .testTarget(name: "YcodeCompletionTests", dependencies: ["YcodeCompletion", "YcodeAssistant"]),
        .target(name: "YcodeBuild", dependencies: ["YcodeProject", "YcodePlist", "YcodeWorkspace", "YcodeSubprocess"]),
        .target(name: "YcodeDebug", dependencies: ["YcodeSubprocess"]),
        .testTarget(name: "YcodeBuildTests", dependencies: ["YcodeBuild"]),
        // Previews (specs/ide/previews.md): discovery, payload and host generation, the update planner, the screen layout
        .target(name: "YcodePreviews", dependencies: ["YcodeBuild", "YcodeSubprocess"]),
        .testTarget(name: "YcodePreviewsTests", dependencies: ["YcodePreviews"]),
        .testTarget(name: "YcodeDebugTests", dependencies: ["YcodeDebug"]),
        // Language services (specs/ide/language.md): LSP client for sourcekit-lsp
        .target(name: "YcodeLanguage", dependencies: ["YcodeDebug", "YcodeSubprocess"]),
        .testTarget(name: "YcodeLanguageTests", dependencies: ["YcodeLanguage", "YcodeDebug"]),
        .testTarget(name: "YcodePlistTests", dependencies: ["YcodePlist"]),
        .testTarget(name: "YcodeProjectTests", dependencies: ["YcodeProject"], resources: [.copy("Fixtures")]),
        .testTarget(name: "YcodeWorkspaceTests", dependencies: ["YcodeWorkspace"], resources: [.copy("Fixtures")]),
        .testTarget(name: "YcodeSettingsTests", dependencies: ["YcodeSettings"]),
        .testTarget(name: "YcodeMachOTests", dependencies: ["YcodeMachO"]),
        .testTarget(name: "YcodeDarwinABITests", dependencies: ["YcodeDarwinABI"]),
        .testTarget(name: "YcodeDarwinKernelTests", dependencies: ["YcodeDarwinKernel"]),
        .testTarget(name: "YcodeXPCTests", dependencies: ["YcodeXPC"]),
        .testTarget(name: "YcodeMetalHostTests", dependencies: ["YcodeMetalHost", "YcodeXPC", "YcodeDarwinKernel"]),
        .testTarget(name: "YcodeVulkanTests", dependencies: ["YcodeVulkan"]),
        .testTarget(name: "YcodeHostServicesTests", dependencies: ["YcodeHostServices", "YcodeDarwinKernel", "YcodeXPC", "CYcodeCamera", "CYcodeCodec", "YcodeDisplayStream"]),
        .testTarget(name: "YcodeSimdTests", dependencies: ["ycode-simd", "CYcodeCodec"]),
        .testTarget(name: "YcodeDisplayStreamTests", dependencies: ["YcodeDisplayStream", "CYcodeCodec"]),
        // The portable viewer: stream client, canvas, touches, layout, scripts (display-stream.md §13)
        .target(name: "YcodeRemoteViewer", dependencies: ["YcodeDisplayStream", "CYcodeCodec", "CYcodeVideo", "YcodeDeviceModel"]),
        .testTarget(name: "YcodeRemoteViewerTests", dependencies: ["YcodeRemoteViewer", "YcodeDisplayStream", "YcodeDeviceModel", "CYcodeCodec"]),
    ]
)

// The release's version (ycode/VERSION is the source of truth); every shipped tool's `--version`.
package.targets += [
    .target(name: "YcodeRelease", dependencies: ["YcodeSubprocess"]),
    .testTarget(name: "YcodeReleaseTests", dependencies: ["YcodeRelease"]),
]

// The AppKit shell and app exist only on macOS.
#if os(macOS)
package.products += [.executable(name: "YcodeApp", targets: ["YcodeApp"]),
                     .executable(name: "ycode-sim-viewer", targets: ["ycode-sim-viewer"]),
                     // The agent ycodebuild inserts into a test host app (specs/ide/testing.md, "Ycode implementation").
                     // SimGuestAgents/build-test-agent.sh builds the same sources for the iOS simulator.
                     .library(name: "YcodeTestAgent", type: .dynamic, targets: ["YcodeTestAgent", "CYcodeTestAgentLoader"])]
package.targets += [
    .target(name: "CYcodeTestAgentLoader"),
    .target(name: "YcodeTestAgent"),
    // The simulator viewer (display-stream.md; scripts/ycode-sim-try)
    // The device windows (compact window, canvas, frame, controls; specs/ide/device-hub.md), shared by the viewer and the IDE
    .target(name: "YcodeDeviceUI", dependencies: ["YcodeDisplayStream", "YcodeSimFeatures", "YcodeDeviceModel"]),
    .testTarget(name: "YcodeDeviceUITests", dependencies: ["YcodeDeviceUI", "YcodeDeviceModel", "YcodeDisplayStream"]),
    .executableTarget(name: "ycode-sim-viewer", dependencies: ["YcodeRelease", "YcodeDisplayStream", "YcodeSimFeatures", "YcodeDeviceModel", "YcodeDeviceUI", "YcodeRemoteViewer", "YcodeSimLink", "YcodeSubprocess"]),
    .target(name: "YcodeUI", dependencies: ["YcodeMCP", "YcodeIDECore", "YcodeCompletion", "YcodePreviews", "YcodeProject", "YcodeWorkspace", "YcodeSettings", "YcodeBuild", "YcodeDebug", "YcodeLanguage", "YcodeXcodebuild", "YcodeSubprocess", "YcodeAssistant", "YcodeSimFeatures", "YcodeDeviceModel", "YcodeDeviceUI", "YcodeProfiler", "YcodeSimControl"]),
    .executableTarget(name: "YcodeApp", dependencies: ["YcodeRelease", "YcodeUI"]),
    .testTarget(name: "YcodeUITests", dependencies: ["YcodeMCP", "YcodeUI", "YcodeIDECore", "YcodeCompletion", "YcodePreviews", "YcodeDisplayStream", "YcodeSimFeatures", "YcodeDeviceModel", "YcodeDeviceUI", "YcodeBuild", "YcodeDebug", "YcodeLanguage", "YcodeXcodebuild", "YcodeSubprocess", "YcodeAssistant", "YcodeProfiler", "YcodeBuildServer", "YcodeIDEShell", "YcodeSimControl"]),
]
#else
// The Linux viewer: an SDL 3 window (loaded at run time) on the portable viewer (display-stream.md §13).
package.products += [.executable(name: "ycode-sim-viewer", targets: ["ycode-sim-viewer"]),
                     .library(name: "YcodeRemoteViewerSDL", targets: ["YcodeRemoteViewerSDL"])]
package.targets += [
    .target(name: "YcodeRemoteViewerSDL", dependencies: ["YcodeRemoteViewer", "YcodeDisplayStream", "YcodeDeviceModel", "YcodeSimLink"],
            linkerSettings: [.linkedLibrary("dl")]),
    .executableTarget(name: "ycode-sim-viewer", dependencies: ["YcodeRelease", "YcodeRemoteViewerSDL", "YcodeRemoteViewer", "YcodeDisplayStream"]),
]
#endif

// The simulator link (specs/simulator/sim-link.md): Ycode's own authenticated,
// encrypted connection between a client (the IDE, the viewer, `ycode sim
// remote`) and a simulator host's `ycode-simhost`: Noise XX handshakes with
// pinned Ed25519 identities, pairing codes, the control protocol, uploads and
// the UDP media channel. Cryptography from swift-crypto (Apache-2.0).
package.dependencies += [.package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0")]
package.products += [.library(name: "YcodeSimLink", targets: ["YcodeSimLink"]),
                     .executable(name: "ycode-simhost", targets: ["ycode-simhost"])]
package.targets += [
    .target(name: "YcodeSimLink", dependencies: ["YcodeDisplayStream", "YcodeSubprocess", "YcodeSimFeatures", .product(name: "Crypto", package: "swift-crypto")]),
    .testTarget(name: "YcodeSimLinkTests", dependencies: ["YcodeSimLink", "YcodeDisplayStream"]),
    .executableTarget(name: "ycode-simhost", dependencies: ["YcodeRelease", "YcodeSimLink"]),
]

// The headset viewer (specs/simulator/xr-viewer.md): a visionOS device in an
// OpenXR headset. CYcodeOpenXR opens the Khronos OpenXR loader and the Vulkan
// loader at run time (headers vendored: OpenXR-SDK 1.1.47, Apache-2.0 OR MIT;
// the CVulkan target's Vulkan headers); no runtime is linked. On macOS it
// builds as stubs and the viewer reports that OpenXR is not offered.
package.products += [.executable(name: "ycode-xr-viewer", targets: ["ycode-xr-viewer"])]
package.targets += [
    .target(name: "CYcodeOpenXR", exclude: ["openxr/LICENSE"], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
    .target(name: "YcodeXRViewer", dependencies: ["CYcodeOpenXR", "CYcodeVideo", "CYcodeCodec", "YcodeDisplayStream", "YcodeRemoteViewer", "YcodeXRReprojection", "YcodeSubprocess"]),
    .executableTarget(name: "ycode-xr-viewer", dependencies: ["YcodeRelease", "YcodeXRViewer", "YcodeSimLink", "YcodeDisplayStream"]),
    .testTarget(name: "YcodeXRViewerTests", dependencies: ["YcodeXRViewer", "YcodeDisplayStream", "YcodeRemoteViewer", "CYcodeCodec", "CYcodeOpenXR", "CYcodeVideo"]),
]

// Depth re-projection for the headset viewer (specs/simulator/xr-depth.md):
// the depth codec, the re-projection math, the CPU reference warp and, in
// CYcodeXRReprojection, the GPU path (Vulkan through vkGetInstanceProcAddr on
// the viewer's OpenXR device, or a device of its own for tests; Ycode's own
// GLSL, compiled once to SPIR-V by scripts/xr-depth-shaders.sh). Builds and
// tests everywhere; the GPU tests run where a Vulkan loader is installed.
package.targets += [
    .target(name: "CYcodeXRReprojection", exclude: ["shaders"], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux])), .linkedLibrary("pthread", .when(platforms: [.linux]))]),
    .target(name: "YcodeXRReprojection", dependencies: ["CYcodeXRReprojection", "CYcodeCodec", "YcodeDisplayStream"]),
    .testTarget(name: "YcodeXRReprojectionTests", dependencies: ["YcodeXRReprojection", "YcodeDisplayStream", "CYcodeVideo"]),
]

// The editor's portable syntax layer (specs/ide/source-editor.md, "Ycode
// implementation"): highlighting tokens for Swift (swift-syntax's parser,
// Apache-2.0) and hand-written line lexers for the other languages, the
// incremental highlighter, the bracket structure and the typing rules.
// Builds and tests on macOS and Linux; YcodeIDECore and the editors use it.
package.dependencies += [.package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0")]
package.products += [.library(name: "YcodeSyntax", targets: ["YcodeSyntax"])]
package.targets += [
    .target(name: "YcodeSyntax", dependencies: [.product(name: "SwiftSyntax", package: "swift-syntax"),
                                                .product(name: "SwiftParser", package: "swift-syntax"),
                                                .product(name: "SwiftIDEUtils", package: "swift-syntax")]),
    .testTarget(name: "YcodeSyntaxTests", dependencies: ["YcodeSyntax"]),
    // Highlighting and typing measurements (build it in release).
    .executableTarget(name: "ycode-syntax-bench", dependencies: ["YcodeSyntax"]),
]

// The IDE's portable core (docs/PARITY.md §5, milestone L0): the model
// shared by the macOS AppKit shell and the Linux SwiftUI shell. Builds and
// tests on macOS and Linux; YcodeUI re-exports it.
package.targets += [
    .target(name: "YcodeIDECore", dependencies: ["YcodeRelease", "YcodeSyntax", "YcodeProject", "YcodeWorkspace", "YcodeSettings", "YcodePlist", "YcodeBuild", "YcodeDebug",
                                                 "YcodeLanguage", "YcodeXcodebuild", "YcodeSubprocess", "YcodeAssistant", "YcodeCompletion", "YcodeProfiler",
                                                 "YcodePreviews", "YcodeDeviceModel", "YcodeSimFeatures", "YcodeStrings",
                                                 // SHA-256 and the asset service's ES256 chain (runtime downloads, route B).
                                                 .product(name: "Crypto", package: "swift-crypto")]),
    .testTarget(name: "YcodeIDECoreTests", dependencies: ["YcodeIDECore", "YcodeSyntax", "YcodeProject", "YcodeWorkspace", "YcodeSettings", "YcodePlist",
                                                          "YcodeBuild", "YcodeDebug", "YcodeLanguage", "YcodeXcodebuild", "YcodeSubprocess",
                                                          "YcodeAssistant", "YcodeProfiler", "YcodePreviews", "YcodeDeviceModel", "YcodeSimFeatures"],
                exclude: ["Fixtures"]),
]

// App icons and compiled asset catalogs (specs/formats/README-icon.md): the
// .icon document model, and the Assets.car writer, reader and compiler.
// Portable (Foundation only).
package.products += [.library(name: "YcodeIcon", targets: ["YcodeIcon"]),
                     .library(name: "YcodeAssetCatalog", targets: ["YcodeAssetCatalog"])]
package.targets += [
    .target(name: "YcodeIcon"),
    .target(name: "YcodeAssetCatalog", dependencies: ["YcodeIcon"]),
    .testTarget(name: "YcodeIconTests", dependencies: ["YcodeIcon"]),
    .testTarget(name: "YcodeAssetCatalogTests", dependencies: ["YcodeAssetCatalog", "YcodeIcon"]),
]

// String Catalogs (specs/ide/string-catalog.md, "Ycode implementation"): the
// catalog model, the compiler to .strings/.stringsdict (`ycode strings
// compile`, also swift-build's `xcstringstool`), extraction from Swift
// (swift-syntax) and Objective-C sources, merging, and conversion of
// .strings/.stringsdict tables. Portable (macOS and Linux).
package.products += [.library(name: "YcodeStrings", targets: ["YcodeStrings"])]
package.targets += [
    .target(name: "YcodeStrings", dependencies: ["YcodeSubprocess", .product(name: "SwiftSyntax", package: "swift-syntax"),
                                                 .product(name: "SwiftParser", package: "swift-syntax")]),
    .testTarget(name: "YcodeStringsTests", dependencies: ["YcodeStrings"]),
]

// ycodebuild: an xcodebuild-compatible command line (specs/xcodebuild/).
package.products += [.executable(name: "ycodebuild", targets: ["ycodebuild-cli"]),
                     .library(name: "YcodeBuildServer", targets: ["YcodeBuildServer"]),
                     .executable(name: "ycode-bsp", targets: ["ycode-bsp"])]
package.targets += [
    // Code signing (specs/ide/signing.md): Foundation only, because ycode-swb compiles the same sources.
    .target(name: "YcodeSigning", dependencies: ["YcodeSubprocess"]),
    .testTarget(name: "YcodeSigningTests", dependencies: ["YcodeSigning"]),
    .target(name: "YcodeXcodebuild", dependencies: ["YcodeRelease", "YcodeProject", "YcodeWorkspace", "YcodeSettings", "YcodePlist", "YcodeBuild", "YcodeSubprocess", "YcodeSigning"]),
    // Target and directory are not named "ycodebuild": that collides with YcodeBuild on case-insensitive file systems.
    .executableTarget(name: "ycodebuild-cli", dependencies: ["YcodeRelease", "YcodeXcodebuild"], path: "Sources/ycodebuild-cli"),
    .testTarget(name: "YcodeXcodebuildTests", dependencies: ["YcodeXcodebuild", "YcodeProject"]),
    // The build server sourcekit-lsp asks for compiler arguments in projects and workspaces (specs/ide/language.md §BSP)
    .target(name: "YcodeBuildServer", dependencies: ["YcodeXcodebuild", "YcodeBuild", "YcodeProject", "YcodeWorkspace", "YcodeSettings", "YcodeDebug", "YcodeSubprocess"]),
    .executableTarget(name: "ycode-bsp", dependencies: ["YcodeRelease", "YcodeBuildServer"]),
    .testTarget(name: "YcodeBuildServerTests", dependencies: ["YcodeBuildServer", "YcodeLanguage", "YcodeDebug", "YcodeXcodebuild", "ycode-bsp", "YcodeIDECore",
                                                              "YcodeSubprocess", "YcodeWorkspace"]),
]

// The SwiftUI workspace shell (docs/PARITY.md §5, milestone L1).
// YcodeIDEShell holds its view models (no toolkit, tested everywhere);
// ycode-ide holds the views and the app. On Linux the views build against
// OpenViews (frameworks/swiftui, Ycode's own SwiftUI: its `SwiftUI`
// module); they are left out when that folder is not next to this package
// (an rsync of ycode/ alone). On macOS they build against Apple's SwiftUI;
// the macOS product is still the AppKit YcodeApp.
// YcodeEditorKit is the source editor's model without a toolkit (docs/PARITY.md §5.9).
package.products += [.library(name: "YcodeIDEShell", targets: ["YcodeIDEShell"]), .library(name: "YcodeEditorKit", targets: ["YcodeEditorKit"])]
package.targets += [
    .target(name: "YcodeEditorKit", dependencies: ["YcodeSyntax", "YcodeSubprocess"]),
    .testTarget(name: "YcodeEditorKitTests", dependencies: ["YcodeEditorKit", "YcodeSyntax"]),
    .target(name: "YcodeIDEShell", dependencies: ["YcodeIDECore", "YcodeSyntax", "YcodeBuild", "YcodeXcodebuild", "YcodeSimLink", "YcodeEditorKit", "YcodeDebug", "YcodeAssistant",
                                                  "YcodePreviews", "YcodeDeviceModel", "YcodeSubprocess", "YcodeRemoteViewer", "YcodeDisplayStream", "YcodeSimFeatures", "CYcodeCodec", "YcodeSimControl", "YcodeSigning", "YcodeCodeSigner", "YcodeStrings"]),
    .testTarget(name: "YcodeIDEShellTests", dependencies: ["YcodeIDEShell", "YcodeIDECore", "YcodeSyntax", "YcodeBuild", "YcodeEditorKit", "YcodeCompletion", "YcodeDebug", "YcodeAssistant",
                                                          "YcodePreviews", "YcodeDeviceModel", "YcodeDisplayStream", "YcodeSimControl"]),
]
// Agent mode (specs/ide/coding-assistant.md, "Ycode implementation"): the
// Ycode MCP server (`ycode mcp`, and in-process for the IDE's agents), the
// JSON-RPC layer it shares with the Agent Client Protocol client, and ACP
// agents as coding-assistant back ends. Portable (macOS and Linux).
package.products += [.library(name: "YcodeMCP", targets: ["YcodeMCP"])]
package.targets += [
    .target(name: "YcodeMCP", dependencies: ["YcodeIDECore", "YcodeIDEShell", "YcodeAssistant", "YcodeCompletion", "YcodeBuild", "YcodePreviews",
                                             "YcodeProject", "YcodeSettings", "YcodeWorkspace", "YcodeSubprocess", "YcodeSimControl"]),
    .testTarget(name: "YcodeMCPTests", dependencies: ["YcodeMCP", "YcodeIDECore", "YcodeAssistant", "YcodeCompletion", "YcodeBuild", "ycode"]),
]
if let i = package.targets.firstIndex(where: { $0.name == "ycode" }) {
    package.targets[i].dependencies += ["YcodeMCP", "YcodeIDEShell"]
}

// XIDE: the terminal in the debug area. SwiftTerm (MIT) without its picture decoders.
package.dependencies += [.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6", traits: [])]
package.targets += [
    .target(name: "YcodeTerminal", dependencies: ["SwiftTerm", "YcodeSubprocess"]),
    .testTarget(name: "YcodeTerminalTests", dependencies: ["YcodeTerminal"]),
]
if let i = package.targets.firstIndex(where: { $0.name == "YcodeIDEShell" }) { package.targets[i].dependencies.append("YcodeTerminal") }

#if os(Linux) || os(Windows)
if FileManager.default.fileExists(atPath: Context.packageDirectory + "/../frameworks/swiftui/Package.swift") {
    package.dependencies += [.package(path: "../frameworks/swiftui")]
    package.products += [.executable(name: "ycode-ide", targets: ["ycode-ide"])]
    package.targets += [
        .executableTarget(name: "ycode-ide", dependencies: ["YcodeRelease", "YcodeIDEShell", "YcodeIDECore", "YcodeSyntax", "YcodeBuild", "YcodeEditorKit", "YcodeCompletion", "YcodeAssistant",
                                                          "YcodePreviews", "YcodeSubprocess",
                                                          .product(name: "SwiftUI", package: "swiftui"),
                                                          .product(name: "OVPlatform", package: "swiftui"),
                                                          .product(name: "OVDBus", package: "swiftui")],
                          resources: [.copy("Languages")]),
    ]
    // The device windows' glyphs, shared by the device window and the IDE's Device Hub (device-hub.md, 2026-11-17).
    package.targets += [
        .target(name: "YcodeDeviceViews", dependencies: ["YcodeDeviceModel", "YcodeRemoteViewer", .product(name: "SwiftUI", package: "swiftui")]),
    ]
    if let i = package.targets.firstIndex(where: { $0.name == "ycode-ide" }) {
        package.targets[i].dependencies += ["YcodeTerminal", "YcodeMCP", "YcodeDeviceViews", "YcodeRemoteViewer", "YcodeDeviceModel", "YcodeSimLink"]
    }
    // The device window's toolbar and inspector are drawn by OpenViews (cross-platform-parity.md §13).
    if let i = package.targets.firstIndex(where: { $0.name == "ycode-sim-viewer" }) {
        package.targets[i].dependencies += ["YcodeDeviceViews", .product(name: "SwiftUI", package: "swiftui"),
                                            .product(name: "OVRender", package: "swiftui")]
    }
}
#else
package.products += [.executable(name: "ycode-ide", targets: ["ycode-ide"])]
package.targets += [
    .executableTarget(name: "ycode-ide", dependencies: ["YcodeRelease", "YcodeIDEShell", "YcodeIDECore", "YcodeSyntax", "YcodeBuild", "YcodeEditorKit", "YcodeCompletion", "YcodeAssistant",
                                                      "YcodePreviews"],
                      resources: [.copy("Languages")]),
]
#endif

// The offscreen guard (README.md, "Nothing on screen"): linked into every
// macOS test target, it keeps every window, panel, alert and menu of a test
// process off the displays (YCODE_TESTS_ON_SCREEN=1 turns it off).
#if os(macOS)
package.targets += [
    .target(name: "CYcodeTestOffscreen", path: "Tests/CYcodeTestOffscreen",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreGraphics")]),
]
for i in package.targets.indices where package.targets[i].type == .test {
    package.targets[i].dependencies.append("CYcodeTestOffscreen")
}
#endif

// ycrun (specs/ide/ycrun.md, docs/YCRUN.md): Ycode's xcrun-style front end
// for its own simulators: `ycrun simctl <verb>` with simctl's verbs on
// Ycode's simulator (this machine on arm64 Linux with KVM, else a simulator
// host over ssh), and `ycrun remote setup` for a host from scratch.
// YcodeSimControl holds the logic (placement, hosts, verbs, the setup
// wizard); portable (macOS and Linux).
package.products += [.executable(name: "ycrun", targets: ["ycrun"])]
package.targets += [
    .target(name: "YcodeSimControl", dependencies: ["YcodeRelease", "YcodeIDECore", "YcodeBuild", "YcodeSubprocess", "YcodeSimLink", "YcodeSimFeatures",
                                                   // PNG decoding for the Accessibility Inspector's live screenshots.
                                                   "YcodeAssetCatalog"]),
    .testTarget(name: "YcodeSimControlTests", dependencies: ["YcodeSimControl", "YcodeIDECore", "YcodeSimLink", "YcodeSimFeatures"]),
    .executableTarget(name: "ycrun", dependencies: ["YcodeRelease", "YcodeSimControl"]),
]

// Sharing a running simulator device by link (docs/beta7/b7-share.md): the
// share server (HTTP/1.1, WebSocket, TLS 1.3 with swift-crypto), the relay
// of the display stream to browsers, and the built-in web viewer.
package.targets += [
    .target(name: "YcodeSimShare", dependencies: ["YcodeDisplayStream", "YcodeSimLink", "YcodeSubprocess", .product(name: "Crypto", package: "swift-crypto")]),
    .testTarget(name: "YcodeSimShareTests", dependencies: ["YcodeSimShare", "YcodeDisplayStream"]),
]
for (t, d) in [("YcodeSimControl", "YcodeSimShare"), ("YcodeSimControlTests", "YcodeSimShare"), ("YcodeMCP", "YcodeSimShare"), ("YcodeUI", "YcodeSimShare"),
               ("YcodeUITests", "YcodeSimShare"), ("YcodeIDEShell", "YcodeSimShare"), ("YcodeIDEShellTests", "YcodeSimShare"), ("ycode-ide", "YcodeSimShare")] {
    if let i = package.targets.firstIndex(where: { $0.name == t }) { package.targets[i].dependencies.append(.byName(name: d)) }
}

// Signing without Apple's codesign, on macOS and Linux (specs/ide/signing.md §8,
// docs/beta7/b7-signing.md): PKCS #12 identities, the CMS signature and the
// App Store Connect API key, with swift-crypto. Parts adapted from xtool (MIT).
package.targets += [
    .target(name: "YcodeCodeSigner", dependencies: ["YcodeSigning", "YcodeSubprocess", .product(name: "Crypto", package: "swift-crypto"),
                                                    .product(name: "_CryptoExtras", package: "swift-crypto")]),
    .testTarget(name: "YcodeCodeSignerTests", dependencies: ["YcodeCodeSigner", "YcodeSigning"]),
]
if let i = package.targets.firstIndex(where: { $0.name == "ycode" }) { package.targets[i].dependencies.append("YcodeCodeSigner") }
// B7-SIGNBUILD: the Signing & Capabilities status and Settings ▸ Accounts identities use the resolver and the identity store.
for n in ["YcodeIDECore", "YcodeIDECoreTests"] { if let i = package.targets.firstIndex(where: { $0.name == n }) { package.targets[i].dependencies += ["YcodeSigning", "YcodeCodeSigner"] } }
// B7-SIGNBUILD: swift-build engines sign after the build where swift-build cannot (PostBuildSigning.swift).
if let i = package.targets.firstIndex(where: { $0.name == "YcodeBuild" }) { package.targets[i].dependencies += ["YcodeCodeSigner", "YcodeSettings"] }
// Distribute App: re-signing exports and App Store Connect uploads (B7-ARCHIVE, specs/ide/distribution.md).
if let i = package.targets.firstIndex(where: { $0.name == "YcodeXcodebuild" }) { package.targets[i].dependencies.append("YcodeCodeSigner") }
if let i = package.targets.firstIndex(where: { $0.name == "YcodeXcodebuildTests" }) { package.targets[i].dependencies.append("YcodeCodeSigner") }
#if os(macOS)
if let i = package.targets.firstIndex(where: { $0.name == "YcodeCodeSignerTests" }) { package.targets[i].dependencies.append("CYcodeTestOffscreen") }
#endif

// Automatically manage signing (docs/beta7/b7-autoprov.md): the backend-neutral
// provisioning protocol, its App Store Connect implementation and the engine.
package.targets += [
    .target(name: "YcodeProvisioning", dependencies: ["YcodeCodeSigner", "YcodeSigning", "YcodeSubprocess", .product(name: "Crypto", package: "swift-crypto"),
                                                      .product(name: "_CryptoExtras", package: "swift-crypto")]),
    .testTarget(name: "YcodeProvisioningTests", dependencies: ["YcodeProvisioning", "YcodeCodeSigner", "YcodeSigning"]),
]
for name in ["ycode", "YcodeXcodebuild", "YcodeIDECore", "YcodeIDECoreTests", "YcodeUITests", "YcodeIDEShellTests"] {
    if let i = package.targets.firstIndex(where: { $0.name == name }) { package.targets[i].dependencies.append("YcodeProvisioning") }
}

// Apple Account sign-in and developer services (B7-APPLEID, docs/beta7/b7-appleid.md); parts adapted from xtool (MIT).
package.targets += [.target(name: "YcodeAppleID", dependencies: ["YcodeCodeSigner", "YcodeSigning", "YcodeProvisioning", "YcodeSubprocess", "CYcodeCurl", .product(name: "Crypto", package: "swift-crypto"), .product(name: "_CryptoExtras", package: "swift-crypto")]), .testTarget(name: "YcodeAppleIDTests", dependencies: ["YcodeAppleID", "YcodeCodeSigner", "YcodeSigning", "YcodeProvisioning"])]
// B7-ANISETTE: libcurl through dlopen, for Apple hosts on Linux with Apple's root (AppleHostsTLS.swift).
package.targets += [.target(name: "CYcodeCurl", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))])]
for t in ["YcodeUI", "YcodeIDEShell", "ycode-ide", "YcodeUITests", "ycode", "ycodebuild-cli"] { if let i = package.targets.firstIndex(where: { $0.name == t }) { package.targets[i].dependencies.append("YcodeAppleID") } }

// XIDE: iPhone apps without xtool, which Windows does not have: the SDK from Xcode's .xip, building, signing and installing.
package.products += [.executable(name: "xide-ios", targets: ["xide-ios"])]
package.targets += [
    .target(name: "YcodeIOSKit", dependencies: ["YcodeXcodebuild", "YcodeBuild", "YcodeAssetCatalog", "YcodeMachO", "YcodeSigning", "YcodeCodeSigner", "YcodeProvisioning", "YcodeAppleID", "YcodeSubprocess"]),
    .executableTarget(name: "xide-ios", dependencies: ["YcodeIOSKit", "YcodeSubprocess"]),
    .testTarget(name: "YcodeIOSKitTests", dependencies: ["YcodeIOSKit", "YcodeAssetCatalog", "YcodeSigning", "YcodeCodeSigner", "YcodeProvisioning", "YcodeSubprocess"]),
]
if let i = package.targets.firstIndex(where: { $0.name == "YcodeIDEShell" }) { package.targets[i].dependencies.append("YcodeIOSKit") }

// Windows (x86-64): the IDE without Ycode's own simulator, whose host needs KVM,
// Unix sockets and Vulkan. The files of the IDE that only serve it stay out as well;
// what else uses them says `#if !os(Windows)`.
#if os(Windows)
let absent: Set<String> = [
    "CKVM", "YcodeHypervisor", "YcodeDarwinABI", "YcodeDarwinKernel", "YcodeXPC", "YcodeHostServices", "YcodeMetalHost", "CVulkan", "YcodeVulkan",
    "CSQLite", "YcodeHealthStore", "CYcodeCamera", "CYcodeCodec", "CYcodeVideo", "YcodeDisplayStream", "ycode-simd",
    "YcodeSimLink", "ycode-simhost", "YcodeSimControl", "YcodeSimShare", "ycrun", "YcodeRemoteViewerSDL", "ycode-sim-viewer",
    "CYcodeOpenXR", "YcodeXRViewer", "ycode-xr-viewer", "CYcodeXRReprojection", "YcodeXRReprojection", "CYcodeGaugeAgent",
    "YcodeHostServicesTests", "YcodeSimdTests", "YcodeRemoteViewerTests",
    "ycode",   // the command line: half of it is for the simulator, and the IDE does not start it
]
let isAbsent = { (d: Target.Dependency) in
    switch d {
    case .byNameItem(let name, _), .targetItem(let name, _): absent.contains(name)
    case .productItem(let name, _, _, _): name == "OVDBus"
    @unknown default: false
    }
}
package.products.removeAll { absent.contains($0.name) || $0.name == "YcodeGaugeAgent" }
package.targets.removeAll { absent.contains($0.name) || absent.contains(String($0.name.dropLast("Tests".count))) && $0.type == .test }
for t in package.targets {
    t.dependencies.removeAll(where: isAbsent)
    switch t.name {
    case "YcodeRemoteViewer": t.sources = ["DeviceWindowFrame.swift", "ViewerLayout.swift"]   // the iPhone panel's layout
    case "YcodeDebug": t.exclude += ["GDBRemote", "StubForward.swift"]
    case "YcodeIDECore":
        t.exclude += ["AppleArchiveReader", "HostSetup", "HostSetupScript", "RuntimeArchiveExpander", "RuntimeAssetQuery", "RuntimeCLI", "RuntimeDirectDownload",
                      "RuntimeDownloadCLI", "RuntimeDownloader", "RuntimeDownloadModel", "RuntimeImageReader", "RuntimeIndex", "RuntimeInstaller",
                      "RuntimeSetupSession", "RuntimeTransport", "RuntimeTrust"].map { "Runtimes/\($0).swift" }
            + ["Session/HeadsetCLI.swift", "Session/StubDebugAttach.swift"]
    case "YcodeIDEShell":
        t.exclude += ["DeviceHubBackend", "DeviceHubFleet", "DeviceHubScreen", "DeviceHubScreen+TVRemote", "DeviceHubShare", "DeviceHubShellModel",
                      "DeviceHubSimHostBackend", "DeviceHubStandIn", "ShellAppModel+DeviceHub", "ShellAppModel+Runtimes", "ShellAXInspectorModel",
                      "ShellNetInspectorModel", "ShellRemoteRun", "ShellRemoteRun+TV", "ShellRemoteRunProgress", "ShellRunIOS", "ShellRunIOSLocal", "ShellSimTest", "ShellSimulatorDebug", "SimDeviceTap",
                      "SimulatorPreviewEngine"].map { "\($0).swift" }
    case "ycode-ide":
        // A program with windows: no console window opens beside it. The stack is Linux's 8 MB: views need more than Windows' 1 MB.
        t.linkerSettings = [.unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup", "-Xlinker", "/STACK:8388608"])]
        t.exclude += ["DeviceHubWindow", "DeviceHubTVRemote", "DeviceHubShare", "DeviceHubCanvas", "DeviceHubFleetViews", "NetInspectorWindow",
                      "AccessibilityInspectorWindow", "AccessibilityInspectorPanes", "RuntimeSetupSheet", "RuntimeDownloadStep", "SettingsPaneComponents",
                      "ShellRunIOSSettings", "EditorBench", "MainThreadSampler"].map { "\($0).swift" }
        // The scripted walks for tests: they drive the simulator's windows too.
        let files = try? FileManager.default.contentsOfDirectory(atPath: Context.packageDirectory + "/Sources/ycode-ide")
        t.exclude += (files ?? []).filter { $0.hasPrefix("ShellDriver") || $0.hasSuffix("Driver.swift") }
    case "YcodeMCP": t.exclude += ["YcodeTools+SimAgent.swift", "YcodeTools+Share.swift", "YcodeTools+Net.swift"]
    // The tests of what stays out.
    case "YcodeMCPTests": t.exclude += ["MCPEndToEndTests.swift", "MCPThorTests.swift"]
    case "YcodeDebugTests": t.exclude += ["GDBRemoteTests.swift", "StubForwardTests.swift"]
    case "YcodeIDECoreTests": t.exclude += ["RuntimeDownload", "RuntimeSetup", "SevenZipLookup", "SimulatorUXSetup"].map { "\($0)Tests.swift" }
    case "YcodeIDEShellTests":
        t.exclude += ["AXInspectorLive", "B7AXInspectShell", "DeviceHubShare", "DeviceHubShell", "DeviceHubSimHost", "RuntimeShell", "ShellNetInspector", "ShellRemoteRun",
                      "ShellRunIOSLive", "ShellRunIOS", "ShellSimTest", "ShellSimulatorDebug", "SimulatorDebugEndToEnd", "SimulatorUX", "TVDestinationShell",
                      "TVHubShell"].map { "\($0)Tests.swift" }
    default: break
    }
}
#endif
