// XIDE: builds an iPhone tweak (File ▸ New ▸ Project… ▸ iPhone Tweak) into a
// .deb. SwiftPM makes the library with xtool's SDK; a .deb is an ar archive of
// two tar files. The project's `control` file names and places the package.

import Foundation
import YcodeIOSKit

public enum TweakBuild {
    /// A tweak project has Debian's `control` file beside Package.swift.
    static func isProject(_ folder: String) -> Bool {
        FileManager.default.fileExists(atPath: folder + "/control") && FileManager.default.fileExists(atPath: folder + "/Package.swift")
    }

    // shortcut: SwiftPM's default build system does not find xtool's iOS SDK ("unable to find platform"), and "native" is deprecated;
    // drop the option when the default works.
    /// Arguments: swift, "debug" or "release", more options for `swift build`.
    static let script = #"""
        set -e
        field() { sed -n "s/^$1: *//p" control | head -n 1; }
        fail() { echo "$(pwd -W 2>/dev/null || pwd)/control:1:1: error: $1"; exit 1; }   # -W: Git's shell on Windows says C:/ and not /c/
        package=$(field Package) version=$(field Version) arch=$(field Architecture)
        case $package in ''|*[!a-z0-9.+-]*) fail "Package must have only lowercase letters, digits, dots and hyphens." ;; esac
        case $version in ''|*[!A-Za-z0-9.+~-]*) fail "Version is missing or has a character that is not allowed." ;; esac
        case $arch in
            iphoneos-arm64) root=/var/jb ;;
            iphoneos-arm) root= ;;
            *) fail "Architecture must be iphoneos-arm64 or iphoneos-arm." ;;
        esac
        swift=$1 configuration=$2
        shift 2
        only() { [ $# = 1 ] && [ -f "$1" ] && name=${1%.plist}; }
        only *.plist || fail "The project needs exactly one .plist beside this file: the list of apps to change."
        build() { "$swift" build --build-system native --swift-sdk arm64-apple-ios -c "$configuration" --product "$name" "$@"; }
        build "$@" --quiet
        library=$(build "$@" --show-bin-path 2>/dev/null)/lib$name.dylib

        work=build/work place=build/work/data$root/Library/MobileSubstrate/DynamicLibraries
        rm -rf "$work"
        mkdir -p "$place" "$work/control"
        cp "$library" "$place/$name.dylib"
        cp "$name.plist" "$place/"
        cp control "$work/control/"
        cd "$work"
        echo 2.0 > debian-binary
        for part in control data; do tar -C $part --owner=0 --group=0 --numeric-owner -czf $part.tar.gz .; done
        deb=${package}_${version}_$arch.deb
        {
            printf '!<arch>\n'
            for part in debian-binary control.tar.gz data.tar.gz; do
                size=$(wc -c < $part)
                printf '%-16s%-12s%-6s%-6s%-8s%-10s`\n' $part 0 0 0 100644 $((size))
                cat $part
                [ $((size % 2)) = 0 ] || echo
            done
        } > "../$deb"
        cd ../..
        rm -rf "$work"
        echo "Built $PWD/build/$deb"
        """#

    static func command(swift: String, configuration: String, options: [String] = []) -> [String] {
        ["/bin/sh", "-c", script, "sh", swift, configuration] + options
    }

    /// The options that tell `swift build` where the iOS SDK is: xtool installs it for SwiftPM, on Windows XIDE keeps its own (as in AppBuilder).
    static func options(_ environment: [String: String]) throws -> [String] {
        #if os(Windows)
        let tools = try IOSTools.find(environment), sdk = IPhoneSDK.standard(environment)
        guard sdk.isInstalled else { throw IOSKitError(XtoolBuild.noSDK) }
        try sdk.describe(swift: tools.swift, linker: tools.linker)
        return ["--swift-sdks-path", sdk.bundle.deletingLastPathComponent().path] + tools.macros.flatMap { ["-Xswiftc", $0] }
        #else
        return []
        #endif
    }

    /// The app that the project's .plist names first: a run opens it.
    static func app(in folder: String) -> String? {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        guard let plist = all.first(where: { $0.hasSuffix(".plist") }), let data = FileManager.default.contents(atPath: folder + "/" + plist),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return ((list["Filter"] as? [String: Any])?["Bundles"] as? [String])?.first
    }

    /// The newest package in a project's folder.
    static func builtPackage(in folder: String) -> URL? {
        let all = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder + "/build"), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return all.filter { $0.pathExtension == "deb" }.max { date($0) < date($1) }
    }
}
