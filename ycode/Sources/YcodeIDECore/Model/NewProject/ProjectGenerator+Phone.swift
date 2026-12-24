// XIDE: iOS ▸ iPhone App and iPhone Tweak, the two kinds of package XIDE
// builds on Linux: an xtool project, and a tweak that becomes a .deb
// (YcodeIDEShell/TweakBuild.swift).

import Foundation

extension ProjectGenerator {
    static let phoneIgnore = "/.build\n/.bsp\n/xtool\n/build\n"

    static func phoneApp(_ c: GenContext) -> GeneratedProject {
        let m = c.module
        let files: [(String, String)] = [
            ("Package.swift", """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "\(m)",
                platforms: [.iOS(.v17)],
                products: [
                    // The app: exactly one library product.
                    .library(name: "\(m)", targets: ["\(m)"]),
                ],
                targets: [
                    .target(name: "\(m)"),
                ]
            )

            """),
            ("xtool.yml", "version: 1\nbundleID: \(c.bundleID)\n"),
            ("Sources/\(m)/\(c.t)App.swift", """
            import SwiftUI

            @main
            struct \(c.t)App: App {
                var body: some Scene {
                    WindowGroup {
                        ContentView()
                    }
                }
            }

            """),
            ("Sources/\(m)/ContentView.swift", """
            import SwiftUI

            struct ContentView: View {
                @State private var taps = 0

                var body: some View {
                    VStack(spacing: 16) {
                        Image(systemName: "star.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.tint)
                        Text("\(c.lit)")
                            .font(.title)
                        Button("Taps: \\(taps)") {
                            taps += 1
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }
            }

            // Drawn beside the code; Resume starts it.
            #Preview {
                ContentView()
            }

            """),
            (".gitignore", phoneIgnore),
        ]
        return GeneratedProject(folderName: c.n, files: files, project: nil, projectName: c.n, entryFile: "Sources/\(m)/ContentView.swift")
    }

    static func phoneTweak(_ c: GenContext) -> GeneratedProject {
        let m = c.module, start = "\(m)Start"
        // A Debian package name: lowercase letters, digits, "." and "-".
        let id = String(c.bundleID.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") ? $0 : "-" })
        // XLauncher adds load commands to a tweak, so its header needs room.
        let link = "linkerSettings: [.unsafeFlags([\"-Xlinker\", \"-headerpad\", \"-Xlinker\", \"0x1000\", \"-Xlinker\", \"-adhoc_codesign\"])]"
        var files: [(String, String)] = [
            ("Package.swift", """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "\(m)",
                platforms: [.iOS(.v15)],
                products: [
                    .library(name: "\(m)", type: .dynamic, targets: [\(c.objc ? "\"\(m)\"" : "\"\(m)\", \"\(start)\"")]),
                ],
                targets: [
                    \(c.objc ? ".target(name: \"\(m)\", \(link))," : ".target(name: \"\(m)\", swiftSettings: [.swiftLanguageMode(.v5)]),\n        // Runs the tweak when it is loaded: Swift has no code that starts by itself.\n        .target(name: \"\(start)\", dependencies: [\"\(m)\"], \(link)),")
                ]
            )

            """),
            ("xtool.yml", "version: 1\nbundleID: \(c.bundleID)\n"),
            ("control", "Package: \(id)\nName: \(m)\nVersion: 0.0.1\nArchitecture: iphoneos-arm64\nMaintainer: Me\nSection: Tweaks\nDepends: mobilesubstrate\nDescription: Writes a line for every screen that appears.\n"),
            ("\(m).plist", """
            <?xml version="1.0" encoding="UTF-8"?>
            <!-- The apps to change, by bundle ID. -->
            <plist version="1.0">
            <dict>
                <key>Filter</key>
                <dict>
                    <key>Bundles</key>
                    <array>
                        <string>com.example.MyApp</string>
                    </array>
                </dict>
            </dict>
            </plist>

            """),
            (".gitignore", phoneIgnore),
        ]
        let entry: String
        if c.objc {
            entry = "Sources/\(m)/Tweak.m"
            files += [
                ("Sources/\(m)/include/\(m).h", "// Nothing outside the tweak uses it; SwiftPM needs the file.\n"),
                (entry, """
                #import <UIKit/UIKit.h>
                #import <objc/runtime.h>

                static void (*original)(UIViewController *, SEL, BOOL);

                static void replacement(UIViewController *self, SEL cmd, BOOL animated) {
                    original(self, cmd, animated);
                    NSLog(@"[\(m)] %@ appeared", NSStringFromClass([self class]));
                }

                // Runs when the app loads the tweak.
                __attribute__((constructor)) static void start(void) {
                    Method method = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
                    original = (void (*)(UIViewController *, SEL, BOOL))method_setImplementation(method, (IMP)replacement);
                    // Later, because the app's log starts after its tweaks.
                    dispatch_async(dispatch_get_main_queue(), ^{ NSLog(@"[\(m)] loaded"); });
                }

                """),
            ]
        } else {
            entry = "Sources/\(m)/Tweak.swift"
            files += [
                ("Sources/\(start)/include/\(start).h", "// Nothing outside the tweak uses it; SwiftPM needs the file.\n"),
                ("Sources/\(start)/Start.c", "extern void \(m)_start(void);\n\n__attribute__((constructor)) static void start(void) {\n    \(m)_start();\n}\n"),
                (entry, """
                import UIKit

                extension UIViewController {
                    // The two methods change places in start(), so this calls the original.
                    @objc dynamic func \(m)_viewDidAppear(_ animated: Bool) {
                        \(m)_viewDidAppear(animated)
                        NSLog("[\(m)] %@ appeared", String(describing: type(of: self)))
                    }
                }

                /// Runs when the app loads the tweak.
                @_cdecl("\(m)_start")
                public func start() {
                    guard let original = class_getInstanceMethod(UIViewController.self, #selector(UIViewController.viewDidAppear(_:))),
                          let replacement = class_getInstanceMethod(UIViewController.self, #selector(UIViewController.\(m)_viewDidAppear(_:)))
                    else { return }
                    method_exchangeImplementations(original, replacement)
                    // Later, because the app's log starts after its tweaks.
                    DispatchQueue.main.async { NSLog("[\(m)] loaded") }
                }

                """),
            ]
        }
        return GeneratedProject(folderName: c.n, files: files, project: nil, projectName: c.n, entryFile: entry)
    }
}
