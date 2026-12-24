#!/bin/sh
# Installs or updates XIDE for this user, without administrator rights:
#   curl -fsSL https://raw.githubusercontent.com/Xmilon/XIDE/main/install.sh | sh
# Everything goes to ~/.local (the app: ~/.local/share/xide/app). Remove it with
#   curl -fsSL https://raw.githubusercontent.com/Xmilon/XIDE/main/install.sh | sh -s -- remove
set -eu

data=${XDG_DATA_HOME:-$HOME/.local/share}
folder=$data/xide
bin=$HOME/.local/bin
entry=$data/applications/io.github.Xmilon.XIDE.desktop
icon=$data/icons/hicolor/scalable/apps/io.github.Xmilon.XIDE.svg
say() { printf '%s\n' "$*"; }
fail() { say "XIDE was not installed: $*" >&2; exit 1; }

main() {
    if [ "${1:-}" = remove ]; then
        rm -rf "$folder/app" "$folder/app.old" "$folder/tools" "$folder/developer-image" "$folder"/new.*
        rm -f "$bin/xide" "$entry" "$icon"
        say "XIDE is removed. Your projects, settings and the xtool sign-in are still there."
        return
    fi
    [ "$(uname -s)" = Linux ] || fail "it runs on Linux only."
    [ "$(uname -m)" = x86_64 ] || fail "there is no package for $(uname -m) yet."
    for tool in tar sha256sum; do command -v $tool >/dev/null || fail "$tool is missing."; done
    package=${XIDE_PACKAGE:-https://github.com/Xmilon/XIDE/releases/latest/download/XIDE-linux-x86_64.tar.gz}

    mkdir -p "$folder" "$bin" "${entry%/*}" "${icon%/*}"
    new=$(mktemp -d "$folder/new.XXXXXX")
    trap 'rm -rf "$new"' EXIT
    trap 'exit 1' HUP INT TERM
    say "Downloading XIDE"
    get "$package" "$new/${package##*/}"
    get "$package.sha256" "$new/sha256"
    (cd "$new" && sha256sum -c sha256 >/dev/null 2>&1) || fail "the download is damaged. Try again."
    tar -xzf "$new/${package##*/}" -C "$new"
    "$new/XIDE/bin/xide" --version >/dev/null || fail "it does not run on this system."

    # The old version stays until the new one is in place.
    rm -rf "$folder/app.old"
    [ ! -d "$folder/app" ] || mv "$folder/app" "$folder/app.old"
    mv "$new/XIDE" "$folder/app"
    rm -rf "$folder/app.old"
    ln -sf "$folder/app/bin/xide" "$bin/xide"
    cp "$folder/app/share/io.github.Xmilon.XIDE.svg" "$icon"
    cat > "$entry" <<END
[Desktop Entry]
Type=Application
Name=XIDE
GenericName=Integrated Development Environment
GenericName[it]=Ambiente di sviluppo
Comment=Build iPhone apps and run them on your iPhone
Comment[it]=Crea app per iPhone ed eseguile sul tuo iPhone
Exec="$folder/app/bin/xide" %f
Icon=io.github.Xmilon.XIDE
Terminal=false
Categories=Development;IDE;
Keywords=swift;ios;iphone;xcode;
StartupWMClass=io.github.Xmilon.XIDE
END
    say "XIDE $(cat "$folder/app/share/VERSION") is installed. Open it from your apps, or run: $bin/xide"
    say "The first project you open shows the iPhone setup, which does the rest."
}

get() {
    if command -v curl >/dev/null; then curl -fL --progress-bar -o "$2" "$1"
    elif command -v wget >/dev/null; then wget -qO "$2" "$1"
    else fail "curl or wget is needed."; fi || fail "the download did not work ($1). The first release may not be out yet."
}

# (Called last, so a half-downloaded script does nothing.)
main "$@"
