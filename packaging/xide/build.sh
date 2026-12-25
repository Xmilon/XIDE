#!/bin/sh
# Builds XIDE's Linux package: <out>/XIDE-linux-<arch>.tar.gz and its .sha256.
# Runs as root in the container swift:<version>-jammy, whose C library is old
# enough for Ubuntu 22.04 and later, Debian 12, Fedora and Arch
# (.github/workflows/xide.yml). usage: build.sh [out]
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
out=${1:-$root/packaging/xide/out}
arch=$(uname -m)
jobs=${JOBS:-$(nproc)}
sdl=3.4.22
work=$(mktemp -d)
stage=$work/XIDE
install -d "$stage/bin" "$stage/lib" "$stage/libexec/ycode-host" "$stage/share" "$out"

apt-get update -q
apt-get install -yq cmake curl g++ nasm ninja-build patchelf python3 binutils pkg-config \
    libwayland-dev libxkbcommon-dev wayland-protocols libegl1-mesa-dev libdecor-0-dev \
    libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxi-dev libxfixes-dev libxss-dev libxtst-dev libdbus-1-dev

# The window library: not in the oldest systems.
curl -fsSL "https://github.com/libsdl-org/SDL/releases/download/release-$sdl/SDL3-$sdl.tar.gz" | tar -xz -C "$work"
cmake -S "$work/SDL3-$sdl" -B "$work/sdl" -G Ninja -DCMAKE_BUILD_TYPE=Release -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF -DSDL_STATIC=OFF -DSDL_AUDIO=OFF -DSDL_CAMERA=OFF
cmake --build "$work/sdl"
cp -L "$work/sdl/libSDL3.so.0" "$stage/lib/"
cp "$work/SDL3-$sdl/LICENSE.txt" "$stage/share/LICENSE-SDL.txt"

# The iPhone helper.
command -v cargo >/dev/null || { curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal; PATH="$HOME/.cargo/bin:$PATH"; }
RUSTFLAGS="--remap-path-prefix=$HOME=~ --remap-path-prefix=$root=xide" cargo build --release --locked --manifest-path phone/Cargo.toml
install -m755 phone/target/release/xide-phone "$stage/bin/"

# The GPU renderer (GPUCompositor.swift loads it; without it the CPU draws).
RUSTFLAGS="--remap-path-prefix=$HOME=~ --remap-path-prefix=$root=xide" cargo build --release --locked --manifest-path frameworks/swiftui/render/Cargo.toml
install -m755 frameworks/swiftui/render/target/release/libxide_render.so "$stage/lib/"

# The IDE and the tools it starts. Source paths in them become relative.
for tool in ycode-ide ycode ycode-bsp; do
    # shellcheck disable=SC2016 # $ORIGIN is for the dynamic linker
    (cd ycode && swift build -c release -j "$jobs" --product "$tool" -Xlinker -rpath -Xlinker '$ORIGIN/../lib' \
        -Xswiftc -file-prefix-map -Xswiftc "$root=xide" -Xcc -ffile-prefix-map="$root=xide" -Xcxx -ffile-prefix-map="$root=xide")
done
bin=$(cd ycode && swift build -c release --show-bin-path)
for tool in ycode-ide ycode ycode-bsp; do
    # The IDE is installed as xide: the name of its process.
    to=$tool
    [ "$tool" != ycode-ide ] || to=xide
    install -m755 "$bin/$tool" "$stage/bin/$to"; strip "$stage/bin/$to"
done
for folder in "$bin"/*.resources "$bin"/*.bundle; do [ -d "$folder" ] && cp -R "$folder" "$stage/bin/"; done
ln -s xide "$stage/bin/ycode-ide"

python3 packaging/flatpak/copy-runtime-libraries.py /usr/lib/swift/linux "$stage/lib" "$stage/bin"
# Libraries whose version differs between systems; curl and the rest are everywhere.
for lib in $(LD_LIBRARY_PATH="$stage/lib" ldd "$stage/bin/xide" | awk '/libxml2|libicu/ {print $3}'); do cp -L "$lib" "$stage/lib/"; done
# (They look for each other in the same folder, which the system's own copies do not.)
# shellcheck disable=SC2016 # $ORIGIN is for the dynamic linker
for lib in "$stage"/lib/libxml2* "$stage"/lib/libicu*; do patchelf --set-rpath '$ORIGIN' "$lib"; done

# SwiftUI previews compile against these sources on the user's computer
# (PreviewRenderHost.locateOpenViews looks for this folder above bin/).
install -d "$stage/frameworks/swiftui"
tar -C frameworks/swiftui --exclude=.build --exclude=./render/target -cf - . | tar -C "$stage/frameworks/swiftui" -xf -

cp LICENSE THIRD_PARTY_NOTICES.md "$stage/share/"
cp packaging/icon/ycode-icon.svg "$stage/share/io.github.Xmilon.XIDE.svg"
sed -n 's/.*static let version = "\(.*\)"/\1/p' ycode/Sources/YcodeIDECore/App/ProductIdentity.swift > "$stage/share/VERSION"
name=XIDE-linux-$arch.tar.gz
tar -czf "$out/$name" -C "$work" XIDE
(cd "$out" && sha256sum "$name" > "$name.sha256")
ls -l "$out"
