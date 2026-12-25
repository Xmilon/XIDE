// XIDE: the other kinds of iPhone project (iPhone App and iPhone Tweak are in
// ProjectGenerator+Phone.swift). Each is a Swift package with an xtool.yml, so
// that it builds on Linux and Windows: no storyboards and no .metal files,
// which only Apple's tools compile.

import Foundation
import YcodePlist

extension ProjectGenerator {
    /// A target of the package; a product is an app, an extension or a library that others use.
    struct PhoneTarget {
        var name: String
        var needs: [String] = []
        var isProduct = true
    }

    /// The package around the sources in `files`. The first target is the app; the others follow it.
    /// `info` is added to the Info.plist that the build makes.
    static func phonePackage(_ c: GenContext, _ targets: [PhoneTarget], entry: String, files: [(String, String)],
                             info: [(String, PropertyListItem)] = [], options: String = "") -> GeneratedProject {
        let products = targets.filter(\.isProduct)
        let app = targets[0].name
        // xtool names the app after its product, which cannot have spaces.
        let info = (app == c.module && c.n != app ? [("CFBundleDisplayName", .string(c.n))] : []) + info
        let manifest = """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "\(c.module)",
            platforms: [.iOS(.v17)],
            products: [
                // The app\(products.count == 1 ? ": exactly one library product." : ", named in xtool.yml, comes first.")
        \(products.map { "        .library(name: \"\($0.name)\", targets: [\"\($0.name)\"])," }.joined(separator: "\n"))
            ],
            targets: [
        \(targets.map { t in
            let needs = t.needs.isEmpty ? "" : ", dependencies: [\(t.needs.map { "\"\($0)\"" }.joined(separator: ", "))]"
            return "        .target(name: \"\(t.name)\"\(needs)),"
        }.joined(separator: "\n"))
            ]
        )

        """
        var yml = "version: 1\nbundleID: \(c.bundleID)\n"
        if products.count > 1 { yml += "product: \(app)\n" }
        if !info.isEmpty { yml += "infoPath: Info.plist\n" }
        return GeneratedProject(folderName: c.n, files: [("Package.swift", manifest), ("xtool.yml", yml + options)] + files
                                    + (info.isEmpty ? [] : [("Info.plist", infoPlist(info))]) + [(".gitignore", phoneIgnore)],
                                project: nil, projectName: c.n, entryFile: entry)
    }

    /// The SwiftUI app around ContentView.
    static func phoneAppFile(_ type: String) -> String {
        """
        import SwiftUI

        @main
        struct \(type)App: App {
            var body: some Scene {
                WindowGroup {
                    ContentView()
                }
            }
        }

        """
    }

    static func phoneUIKitApp(_ c: GenContext) -> GeneratedProject {
        let folder = "Sources/\(c.module)"
        return phonePackage(c, [PhoneTarget(name: c.module)], entry: "\(folder)/ViewController.swift", files: [
            ("\(folder)/AppDelegate.swift", """
            import UIKit

            @main
            class AppDelegate: UIResponder, UIApplicationDelegate {
                func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                                 options: UIScene.ConnectionOptions) -> UISceneConfiguration {
                    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
                    configuration.delegateClass = SceneDelegate.self
                    return configuration
                }
            }

            """),
            ("\(folder)/SceneDelegate.swift", """
            import UIKit

            class SceneDelegate: UIResponder, UIWindowSceneDelegate {
                var window: UIWindow?

                func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
                    guard let scene = scene as? UIWindowScene else { return }
                    let window = UIWindow(windowScene: scene)
                    window.rootViewController = UINavigationController(rootViewController: ViewController())
                    window.makeKeyAndVisible()
                    self.window = window
                }
            }

            """),
            ("\(folder)/ViewController.swift", """
            import UIKit

            class ViewController: UIViewController {
                private var taps = 0

                override func viewDidLoad() {
                    super.viewDidLoad()
                    title = "\(c.lit)"
                    view.backgroundColor = .systemBackground

                    let button = UIButton(configuration: .borderedProminent())
                    button.setTitle("Taps: 0", for: .normal)
                    button.addAction(UIAction { [weak self, weak button] _ in
                        guard let self else { return }
                        taps += 1
                        button?.setTitle("Taps: \\(taps)", for: .normal)
                    }, for: .touchUpInside)

                    button.translatesAutoresizingMaskIntoConstraints = false
                    view.addSubview(button)
                    NSLayoutConstraint.activate([
                        button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                        button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    ])
                }
            }

            """),
        ], info: [("UIApplicationSceneManifest", pd([("UIApplicationSupportsMultipleScenes", .bool(false))]))])
    }

    static func phoneGame(_ c: GenContext) -> GeneratedProject {
        let folder = "Sources/\(c.module)", technology = c.option(TemplateOptionID.gameTechnology)
        // The scene is the same as in the Xcode project's game.
        var files = gameCore(c, folder: folder, technology: technology).files.filter { $0.0.hasSuffix("/GameScene.swift") }
        files.append(("\(folder)/\(c.t)App.swift", phoneAppFile(c.t)))
        func view(_ type: String, module: String, make: String, more: String = "") -> String {
            """
            import \(module)
            import SwiftUI

            struct ContentView: View {
                var body: some View {
                    GameView()
                        .ignoresSafeArea()
                }
            }

            struct GameView: UIViewRepresentable {
            \(more)    func makeUIView(context: Context) -> \(type) {
                    let view = \(type)()
            \(make)
                    return view
                }

                func updateUIView(_ view: \(type), context: Context) {}
            }

            """
        }
        switch technology {
        case "SceneKit":
            files.append(("\(folder)/ContentView.swift", view("SCNView", module: "SceneKit", make: """
                    view.scene = GameScene.make()
                    view.allowsCameraControl = true
                    view.autoenablesDefaultLighting = true
            """)))
        case "Metal":
            files += [
                ("\(folder)/ContentView.swift", view("MTKView", module: "MetalKit", make: """
                        do {
                            context.coordinator.renderer = try Renderer(view: view)
                        } catch {
                            fatalError("Metal could not start: \\(error)")
                        }
                        view.delegate = context.coordinator.renderer
                """, more: """
                    /// Keeps the renderer: the view does not.
                    final class Coordinator {
                        var renderer: Renderer?
                    }

                    func makeCoordinator() -> Coordinator { Coordinator() }


                """)),
                ("\(folder)/Shaders.swift", #"""
                /// The shaders, in Metal's language. The iPhone compiles them when the game starts.
                let shaders = """
                #include <metal_stdlib>
                using namespace metal;

                struct Fragment {
                    float4 position [[position]];
                    float4 color;
                };

                vertex Fragment triangleVertex(uint id [[vertex_id]]) {
                    const float2 corners[3] = { float2(0, 0.6), float2(-0.6, -0.5), float2(0.6, -0.5) };
                    const float3 colors[3] = { float3(0.95, 0.4, 0.3), float3(0.3, 0.8, 0.5), float3(0.3, 0.5, 0.95) };
                    Fragment out;
                    out.position = float4(corners[id], 0, 1);
                    out.color = float4(colors[id], 1);
                    return out;
                }

                fragment float4 triangleFragment(Fragment in [[stage_in]]) {
                    return in.color;
                }
                """

                """#),
                ("\(folder)/Renderer.swift", """
                import MetalKit

                /// Draws one colored triangle and slowly changes the background.
                @MainActor
                final class Renderer: NSObject, MTKViewDelegate {
                    struct NoMetal: Error {}

                    private let queue: MTLCommandQueue
                    private let pipeline: MTLRenderPipelineState
                    private var time = 0.0

                    init(view: MTKView) throws {
                        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw NoMetal() }
                        self.queue = queue
                        view.device = device
                        view.colorPixelFormat = .bgra8Unorm
                        let library = try device.makeLibrary(source: shaders, options: nil)
                        let descriptor = MTLRenderPipelineDescriptor()
                        descriptor.vertexFunction = library.makeFunction(name: "triangleVertex")
                        descriptor.fragmentFunction = library.makeFunction(name: "triangleFragment")
                        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
                        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
                    }

                    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

                    func draw(in view: MTKView) {
                        time += 1 / Double(max(view.preferredFramesPerSecond, 1))
                        let shade = 0.1 + 0.05 * sin(time)
                        view.clearColor = MTLClearColor(red: shade, green: shade * 1.2, blue: shade * 2, alpha: 1)
                        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                              let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
                        encoder.setRenderPipelineState(pipeline)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                        encoder.endEncoding()
                        buffer.present(drawable)
                        buffer.commit()
                    }
                }

                """),
            ]
        default:
            files.append(("\(folder)/ContentView.swift", """
            import SpriteKit
            import SwiftUI

            struct ContentView: View {
                @State private var scene: GameScene = {
                    let scene = GameScene()
                    scene.scaleMode = .resizeFill
                    return scene
                }()

                var body: some View {
                    SpriteView(scene: scene)
                        .ignoresSafeArea()
                }
            }

            """))
        }
        return phonePackage(c, [PhoneTarget(name: c.module)], entry: "\(folder)/\(technology == "Metal" ? "Renderer" : "GameScene").swift", files: files)
    }

    static func phoneDocumentApp(_ c: GenContext) -> GeneratedProject {
        let folder = "Sources/\(c.module)", t = c.t, type = "\(c.bundleID).document"
        let letters = String(c.n.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12))
        return phonePackage(c, [PhoneTarget(name: c.module)], entry: "\(folder)/ContentView.swift", files: [
            ("\(folder)/\(t)App.swift", """
            import SwiftUI

            @main
            struct \(t)App: App {
                var body: some Scene {
                    DocumentGroup(newDocument: \(t)Document()) { file in
                        ContentView(document: file.$document)
                    }
                }
            }

            """),
            ("\(folder)/\(t)Document.swift", """
            import SwiftUI
            import UniformTypeIdentifiers

            extension UTType {
                /// The app's own kind of file (declared in Info.plist).
                static let appDocument = UTType(exportedAs: "\(type)")
            }

            /// A plain-text document.
            struct \(t)Document: FileDocument {
                static let readableContentTypes = [UTType.appDocument]

                var text = ""

                init() {}

                init(configuration: ReadConfiguration) throws {
                    guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    self.text = text
                }

                func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
                    FileWrapper(regularFileWithContents: Data(text.utf8))
                }
            }

            """),
            ("\(folder)/ContentView.swift", """
            import SwiftUI

            struct ContentView: View {
                @Binding var document: \(t)Document

                var body: some View {
                    TextEditor(text: $document.text)
                        .font(.body.monospaced())
                        .padding(.horizontal)
                }
            }

            """),
        ], info: [
            ("CFBundleDocumentTypes", .array([pd([
                ("CFBundleTypeName", .string("\(c.n) Document")), ("CFBundleTypeRole", .string("Editor")), ("LSHandlerRank", .string("Owner")),
                ("LSItemContentTypes", .array([.string(type)])),
            ])])),
            ("LSSupportsOpeningDocumentsInPlace", .bool(true)),
            ("UISupportsDocumentBrowser", .bool(true)),
            ("UTExportedTypeDeclarations", .array([pd([
                ("UTTypeConformsTo", .array([.string("public.plain-text")])), ("UTTypeDescription", .string("\(c.n) Document")),
                ("UTTypeIdentifier", .string(type)),
                ("UTTypeTagSpecification", pd([("public.filename-extension", .array([.string(letters.isEmpty ? "document" : letters)]))])),
            ])])),
        ])
    }

    static func phoneARApp(_ c: GenContext) -> GeneratedProject {
        let folder = "Sources/\(c.module)"
        return phonePackage(c, [PhoneTarget(name: c.module)], entry: "\(folder)/ContentView.swift", files: [
            ("\(folder)/\(c.t)App.swift", phoneAppFile(c.t)),
            ("\(folder)/ContentView.swift", """
            import ARKit
            import RealityKit
            import SwiftUI

            struct ContentView: View {
                var body: some View {
                    ARViewContainer()
                        .ignoresSafeArea()
                }
            }

            /// The camera's picture with a box on the first table or floor that it finds.
            struct ARViewContainer: UIViewRepresentable {
                func makeUIView(context: Context) -> ARView {
                    let view = ARView(frame: .zero)
                    let anchor = AnchorEntity(plane: .horizontal)
                    anchor.addChild(ModelEntity(mesh: .generateBox(size: 0.1, cornerRadius: 0.01),
                                                materials: [SimpleMaterial(color: .cyan, isMetallic: false)]))
                    view.scene.addAnchor(anchor)
                    return view
                }

                func updateUIView(_ view: ARView, context: Context) {}
            }

            """),
        ], info: [("NSCameraUsageDescription", .string("The camera shows the world your content is placed in."))])
    }

    static func phoneWidgetApp(_ c: GenContext) -> GeneratedProject {
        let m = c.module, widget = "\(m)Widget", shared = "\(m)Shared"
        return phonePackage(c, [PhoneTarget(name: m, needs: [shared]), PhoneTarget(name: widget, needs: [shared]), PhoneTarget(name: shared, isProduct: false)],
                            entry: "Sources/\(widget)/\(widget).swift", files: [
            ("Sources/\(m)/\(c.t)App.swift", phoneAppFile(c.t)),
            ("Sources/\(m)/ContentView.swift", """
            import \(shared)
            import SwiftUI

            struct ContentView: View {
                var body: some View {
                    VStack(spacing: 16) {
                        Text(greeting(at: .now))
                            .font(.title)
                        Text("The widget says the same.")
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                }
            }

            // Drawn beside the code; Resume starts it.
            #Preview {
                ContentView()
            }

            """),
            ("Sources/\(shared)/Greeting.swift", """
            import Foundation

            /// Used by the app and by its widget.
            public func greeting(at date: Date) -> String {
                switch Calendar.current.component(.hour, from: date) {
                case 5..<12: "Good morning"
                case 12..<18: "Good afternoon"
                default: "Good evening"
                }
            }

            """),
            ("Sources/\(widget)/\(widget).swift", """
            import \(shared)
            import SwiftUI
            import WidgetKit

            struct Entry: TimelineEntry {
                let date: Date
            }

            struct Provider: TimelineProvider {
                func placeholder(in context: Context) -> Entry { Entry(date: .now) }

                func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
                    completion(Entry(date: .now))
                }

                /// One entry for each of the next 24 hours; then iOS asks again.
                func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
                    let entries = (0..<24).map { Entry(date: .now + Double($0) * 3600) }
                    completion(Timeline(entries: entries, policy: .atEnd))
                }
            }

            @main
            struct \(widget): Widget {
                var body: some WidgetConfiguration {
                    StaticConfiguration(kind: "\(widget)", provider: Provider()) { entry in
                        Text(greeting(at: entry.date))
                            .containerBackground(.fill.tertiary, for: .widget)
                    }
                    .configurationDisplayName("\(c.lit)")
                    .supportedFamilies([.systemSmall, .systemMedium])
                }
            }

            """),
            ("Widget-Info.plist", infoPlist([("NSExtension", pd([("NSExtensionPointIdentifier", .string("com.apple.widgetkit-extension"))]))])),
        ], options: "extensions:\n  - product: \(widget)\n    bundleID: \(c.bundleID).widget\n    infoPath: Widget-Info.plist\n")
    }

    /// A library has nothing to run, so a small app that uses it comes with it.
    static func phoneLibrary(_ c: GenContext) -> GeneratedProject {
        let m = c.module, demo = "\(m)Demo"
        return phonePackage(c, [PhoneTarget(name: demo, needs: [m]), PhoneTarget(name: m)], entry: "Sources/\(m)/Greeting.swift", files: [
            ("Sources/\(m)/Greeting.swift", """
            /// What an app that uses \(m) can call is public.
            public struct Greeting: Sendable {
                public var name: String

                public init(name: String) {
                    self.name = name
                }

                public var text: String { "Hello, \\(name)!" }
            }

            """),
            ("Sources/\(demo)/\(c.t)DemoApp.swift", phoneAppFile("\(c.t)Demo")),
            ("Sources/\(demo)/ContentView.swift", """
            import \(m)
            import SwiftUI

            struct ContentView: View {
                var body: some View {
                    Text(Greeting(name: "iPhone").text)
                        .font(.title)
                }
            }

            // Drawn beside the code; Resume starts it.
            #Preview {
                ContentView()
            }

            """),
        ])
    }
}
