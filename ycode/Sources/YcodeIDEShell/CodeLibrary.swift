// XIDE: File ▸ Add Code In: a target for C, C++, Objective-C or Rust in an
// xtool package, ready to call from Swift. SwiftPM compiles the first three
// itself; Rust needs a `cargo build` before every build (XtoolEngine).

import Foundation
import YcodeBuild
import YcodeIDECore
import YcodeSubprocess

public enum CodeLibrary: String, CaseIterable, Sendable {
    case c = "C", cxx = "C++", objectiveC = "Objective-C", rust = "Rust"

    var target: String {
        switch self {
        case .c: "CCode"
        case .cxx: "CxxCode"
        case .objectiveC: "ObjCCode"
        case .rust: "RustCode"
        }
    }

    /// What calls it from Swift.
    var call: String {
        switch self {
        case .c: "c_add(2, 3)"
        case .cxx: "cxx_add(2, 3)"
        case .objectiveC: "ObjCGreeter().greeting()"
        case .rust: "rust_add(2, 3)"
        }
    }

    /// The file to write code in.
    var source: String {
        switch self {
        case .c: "Sources/CCode/CCode.c"
        case .cxx: "Sources/CxxCode/CxxCode.cpp"
        case .objectiveC: "Sources/ObjCCode/ObjCGreeter.m"
        case .rust: "rust/src/lib.rs"
        }
    }

    var files: [String: String] {
        switch self {
        case .c: [
            source: "#include \"CCode.h\"\n\nint c_add(int a, int b) {\n    return a + b;\n}\n",
            "Sources/CCode/include/CCode.h": "#pragma once\n\nint c_add(int a, int b);\n",
        ]
        case .cxx: [
            source: "#include \"CxxCode.h\"\n#include <numeric>\n#include <vector>\n\nint cxx_add(int a, int b) {\n    std::vector<int> v{a, b};\n    return std::accumulate(v.begin(), v.end(), 0);\n}\n",
            "Sources/CxxCode/include/CxxCode.h": "// What Swift sees: C declarations. The code behind them is C++.\n#pragma once\n\n#ifdef __cplusplus\nextern \"C\" {\n#endif\n\nint cxx_add(int a, int b);\n\n#ifdef __cplusplus\n}\n#endif\n",
        ]
        case .objectiveC: [
            source: "#import \"ObjCCode.h\"\n\n@implementation ObjCGreeter\n\n- (NSString *)greeting {\n    return @\"Hello from Objective-C\";\n}\n\n@end\n",
            "Sources/ObjCCode/include/ObjCCode.h": "#import <Foundation/Foundation.h>\n\nNS_ASSUME_NONNULL_BEGIN\n\n@interface ObjCGreeter : NSObject\n- (NSString *)greeting;\n@end\n\nNS_ASSUME_NONNULL_END\n",
        ]
        case .rust: [
            source: "#[no_mangle]\npub extern \"C\" fn rust_add(a: i32, b: i32) -> i32 {\n    a + b\n}\n",
            "rust/Cargo.toml": "[package]\nname = \"rustcode\"\nversion = \"0.1.0\"\nedition = \"2021\"\n\n[lib]\ncrate-type = [\"staticlib\"]\n",
            "rust/.gitignore": "/target\n",
            "Sources/RustCode/include/RustCode.h": "// What Swift sees: a C declaration for each `extern \"C\"` function in rust/src/lib.rs.\n#pragma once\n#include <stdint.h>\n\nint32_t rust_add(int32_t a, int32_t b);\n",
            "Sources/RustCode/empty.c": "// SwiftPM needs one source file here; the code is in rust/src.\n",
        ]
        }
    }

    /// Added at the end of Package.swift, so that nothing written there changes.
    func manifestLines(app: String) -> String {
        let settings = switch self {
        case .c, .objectiveC: ""
        case .cxx: ", linkerSettings: [.linkedLibrary(\"c++\")]"
        case .rust: ", linkerSettings: [\n    .unsafeFlags([\"-L\\(Context.packageDirectory)/rust/target/aarch64-apple-ios/release\"]),\n    .linkedLibrary(\"rustcode\"),\n]"
        }
        return "\n// \(rawValue) code\npackage.targets.append(.target(name: \"\(target)\"\(settings)))\npackage.targets.first { $0.name == \"\(app)\" }?.dependencies.append(\"\(target)\")\n"
    }

    /// The target of the first library product in `swift package dump-package`: the app's code.
    static func appTarget(inDump json: String) -> String? {
        struct Dump: Decodable {
            struct Kind: Decodable { var library: [String]? }
            struct Product: Decodable { var type: Kind; var targets: [String] }
            var products: [Product]
        }
        return (try? JSONDecoder().decode(Dump.self, from: Data(json.utf8)))?.products.first { $0.type.library != nil }?.targets.first
    }

    /// Writes the files and adds the target; nothing that exists is replaced. Nil when done, else why not.
    func add(to folder: String, app: String) -> String? {
        let root = URL(fileURLWithPath: folder), manifest = root.appendingPathComponent("Package.swift"), fm = FileManager.default
        for taken in ["Sources/\(target)"] + (self == .rust ? ["rust"] : []) where fm.fileExists(atPath: root.appendingPathComponent(taken).path) {
            return "There is already a folder \(taken) in this project."
        }
        guard let text = try? String(contentsOf: manifest, encoding: .utf8), text.contains(/(?m)^let package\s*=/) else {
            return "Package.swift has no line that starts with \u{201C}let package =\u{201D}."
        }
        do {
            for (path, content) in files {
                let file = root.appendingPathComponent(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(content.utf8).write(to: file, options: .withoutOverwriting)
            }
            try Data((text + manifestLines(app: app)).utf8).write(to: manifest, options: .atomic)
        } catch { return error.localizedDescription }
        return nil
    }

    /// xtool's command, after cargo's when the project has Rust code. Arguments: the xtool command.
    static let rustThenXtool = """
        set -e
        [ -d "$(rustc --print target-libdir --target aarch64-apple-ios)" ] || rustup target add aarch64-apple-ios
        sdk=$("$1" sdk status | sed -n 's/^ *Path: //p')
        for SDKROOT in "$sdk"/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS*.sdk; do :; done
        export SDKROOT
        trap 'kill $cargo; exit 130' INT
        IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --release --message-format short --target aarch64-apple-ios --manifest-path rust/Cargo.toml &
        cargo=$!
        wait $cargo
        trap - INT
        unset SDKROOT
        exec "$@"
        """

    static let noRust = "This project has Rust code, and Rust was not found in PATH. Install it from https://rustup.rs, then build again."

    static func hasRust(_ folder: String) -> Bool { FileManager.default.fileExists(atPath: folder + "/rust/Cargo.toml") }

    /// Cargo's short form, "src/lib.rs:3:5: error[E0425]: text", with the whole path and no code before the colon.
    static func rustLine(_ line: String, in folder: String) -> String {
        guard let m = line.wholeMatch(of: /([^\s:][^:]*\.rs:\d+:\d+): (error|warning)(?:\[\w+\])?: (.*)/) else { return line }
        return (m.1.isAbsolutePath ? "" : folder + "/rust/") + "\(m.1): \(m.2): \(m.3)"
    }
}

extension ShellAppModel {
    /// File ▸ Add Code In.
    func addCode(_ language: CodeLibrary) {
        guard let w = workspace else { return }
        let folder = XtoolBuild.folder(of: BuildRequest.Container(path: w.session.model.url.path)), title = "No \(language.rawValue) code was added"
        guard let swift = ShellToolchain.locate("swift") else { notice = ShellNotice(title, ShellToolchain.noSwift); return }
        guard w.saveAll() else { return }   // Package.swift may have changes in the editor
        Task { [weak self] in
            let dump = await Task.detached { PackageBuildEngine.run([swift, "package", "--package-path", folder, "dump-package"]) }.value
            guard let app = dump.flatMap(CodeLibrary.appTarget) else {
                self?.notice = ShellNotice(title, "Package.swift could not be read, or it has no library product with the app\u{2019}s code.")
                return
            }
            if let why = language.add(to: folder, app: app) { self?.notice = ShellNotice(title, why); return }
            self?.notice = ShellNotice("\(language.rawValue) code was added", "Write it in \(language.source). In Swift:\n\nimport \(language.target)\n\(language.call)")
        }
    }
}
