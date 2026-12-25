#!/usr/bin/env python3
# How fast XIDE is, off the screen: runs it in a headless sway with its own
# driver (ShellDriver+Frames5.swift) on a generated package, and prints each
# number with its goal. Ends with 1 when a goal is missed.
#
#   python3 -I packaging/xide/speed-check.py <xide> [--keep <folder>]
#
# Needs sway and a GPU (without one XIDE draws on the CPU: about twice the
# time per frame). Use a release build on an otherwise idle computer.
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

# The driver's line, what its first group is, the goal in milliseconds.
GOALS = [
    (r"select summary: first frame median ([\d.]+) ms", "click on a file, until it shows (median)", 50),
    (r"open-\d \S+: first frame ([\d.]+) ms", "open another file (slowest)", 100),
    (r"type summary: first frame median ([\d.]+) ", "type a letter, until it shows (median)", 33),
    (r"split-\d: first frame ([\d.]+) ms", "split the editor (slowest)", 100),
    (r"openquickly-\d: first frame ([\d.]+) ms", "Open Quickly (slowest)", 50),
    (r"findbar-\d: first frame ([\d.]+) ms", "find bar (slowest)", 50),
    (r"navigator-slide: .*work median ([\d.]+)", "drag a divider, work per frame", 16.6),
    (r"inspector-(?:hide|show): .*work median ([\d.]+)", "slide the inspector, work per frame", 16.6),
]
FREEZE = 500   # no frame may take this long


def package(folder):
    sources = os.path.join(folder, "Sources", "Speed")
    os.makedirs(sources)
    with open(os.path.join(folder, "Package.swift"), "w") as f:
        f.write('// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: "Speed", targets: [.target(name: "Speed")])\n')
    body = "".join(f"    /// Adds {i} to the value.\n    func add{i}(_ value: Int) -> Int {{\n        let text = \"value \\(value)\"  // {i}\n        return value + text.count + {i}\n    }}\n\n" for i in range(300))
    with open(os.path.join(sources, "Long.swift"), "w") as f:
        f.write("struct Long {\n" + body + "}\n")
    with open(os.path.join(sources, "Bands.swift"), "w") as f:
        f.write("struct Bands {\n" + body[:2500].rsplit("\n\n", 1)[0] + "\n}\n")
    for i in range(28):
        with open(os.path.join(sources, f"File{i:02}.swift"), "w") as f:
            f.write(f"struct File{i:02} {{\n    var name = \"File {i}\"\n    func size() -> Int {{ name.count }}\n}}\n")


def main():
    args = [a for a in sys.argv[1:] if a != "--keep"]
    if not args:
        sys.exit("usage: speed-check.py <xide> [--keep <folder>]")
    keep = args[1] if "--keep" in sys.argv else None
    work = keep or tempfile.mkdtemp(prefix="xide-speed-")
    run, home, project = (os.path.join(work, n) for n in ("run", "home", "Speed"))
    shutil.rmtree(project, ignore_errors=True)
    for d in (run, home):
        os.makedirs(d, mode=0o700, exist_ok=True)
    package(project)
    # Else the iPhone setup opens in a new home, over the editor.
    os.makedirs(home + "/.config", exist_ok=True)
    for name in ("xide", "ycode-ide"):
        with open(f"{home}/.config/{name}.plist", "wb") as f:
            plistlib.dump({"XIDE.offeredPhoneSetup": True}, f)
    config = os.path.join(work, "sway.conf")
    with open(config, "w") as f:
        f.write("output HEADLESS-1 resolution 1920x1080@60Hz scale 1\ndefault_border none\nxwayland disable\n")
    env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "SWAYSOCK")}
    env.update(XDG_RUNTIME_DIR=run)
    sway = subprocess.Popen(["sway", "--unsupported-gpu", "-c", config], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            env=dict(env, WLR_BACKENDS="headless", WLR_LIBINPUT_NO_DEVICES="1"))
    log = os.path.join(work, "xide.log")
    try:
        display = None
        for _ in range(100):
            display = next((n for n in os.listdir(run) if re.fullmatch(r"wayland-\d+", n)), None)
            if display:
                break
            time.sleep(0.1)
        if not display:
            sys.exit("sway did not start")
        env.update(WAYLAND_DISPLAY=display, SDL_VIDEODRIVER="wayland", HOME=home, CFFIXED_USER_HOME=home,
                   XDG_CONFIG_HOME=home + "/.config", XDG_CACHE_HOME=home + "/.cache", XDG_DATA_HOME=home + "/.local/share",
                   DBUS_SESSION_BUS_ADDRESS="disabled:", YCODE_NO_FIRST_LAUNCH="1", OV_FRAME_PHASES="0.1",
                   YCODE_IDE_FRAMES5=os.path.join(work, "shot"))
        with open(log, "w") as out:
            try:
                subprocess.run([args[0], project], env=env, stdout=out, stderr=subprocess.STDOUT, timeout=120, check=False)
            except subprocess.TimeoutExpired:
                print("XIDE did not end by itself within 120 seconds")
    finally:
        sway.send_signal(signal.SIGTERM)
        sway.wait()
    text = open(log, errors="replace").read()
    bad = 0
    for pattern, name, goal in GOALS:
        found = [float(x) for x in re.findall("frames5 " + pattern, text)]
        worst = max(found, default=None)
        ok = worst is not None and worst <= goal
        bad += not ok
        print(f"{'ok  ' if ok else 'MISS'} {name}: {'not measured' if worst is None else f'{worst:.1f} ms'} (goal {goal} ms)")
    frames = [float(x) for x in re.findall(r"^ov-frame ([\d.]+) ms", text, re.M)]
    slowest = max(frames, default=0)
    ok = bool(frames) and slowest <= FREEZE
    bad += not ok
    print(f"{'ok  ' if ok else 'MISS'} slowest of {len(frames)} frames: {slowest:.0f} ms (goal {FREEZE} ms)")
    if not keep:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if bad else 0)


main()
