<div align="center">

<img src="packaging/icon/ycode-icon.svg" width="120" alt="XIDE icon">

# XIDE

**Make iPhone apps on Linux and Windows and run them on your own iPhone.**

Write, build, install and watch your app in one window. No Mac, no jailbreak, a free Apple account is enough.

<img src="docs/xide/images/window.png" width="700" alt="XIDE's window with an app's code and the iPhone that runs it">

<img src="docs/xide/images/guide.png" width="250" alt="The iPhone guide"> <img src="docs/xide/images/assistant.png" width="440" alt="A conversation with the coding assistant">

</div>

> [!WARNING]
> Early work, tried on one PC (Arch Linux, x86-64), one Windows 11 virtual machine and one iPhone. The Windows version is new: see [what was not tried yet](#windows). Keep your projects under version control.

> [!TIP]
> **Not sure how to do this?** Let an AI coding agent do it with you, such as [Claude Code](https://claude.com/claude-code) or [opencode](https://opencode.ai) (free). Install the agent, open it in a new folder and say: *"Read the README of github.com/Xmilon/XIDE and help me install it"*. It can guide you step by step; the sign-in and the questions on the iPhone stay yours.

## What it does

XIDE is [Ycode](https://github.com/MarcoDotIO/Ycode), an open IDE for Apple-platform projects, plus what it takes to run your apps on a real iPhone from Linux or Windows.

| | State |
|---|---|
| **Run on iPhone**: press Run, and XIDE signs, installs and opens the app, shows what it prints, and stops it | Works, tried on one iPhone with iOS 27 over the cable |
| **Swift packages** built for the iPhone, with errors on their lines: on Linux with [xtool](https://xtool.sh), on Windows with XIDE's own tool | Works |
| **New projects** for the iPhone: an app (SwiftUI or UIKit), a game (SpriteKit, SceneKit or Metal), a document app, an AR app, an app with a widget, a library, a tweak. For your computer: a command line tool (Swift, C or C++), a library, a Swift macro, package plug-ins | Every type builds, on Linux and Windows |
| **Windows 11**, without WSL or a virtual machine | New: [what works](#windows) |
| **Xcode projects** (`.xcodeproj`) built with the xtool 2 beta, without storyboards or .metal files | Linux only. Tried on one project, unsigned |
| **Setup with one button**: it downloads Swift and the other tools, prepares the iOS SDK and puts [XLauncher](https://github.com/Xmilon/XLauncher) on the iPhone | New: downloads tried here, system packages tried on bare Arch, Fedora 43 and Ubuntu 24.04 |
| **Your iPhone beside the editor**: see its live screen, touch it with the mouse and type | Works, 30 pictures a second on one iPhone; typing and swipes were tried outside the window only |
| **iPhone Guide** in the Help menu: what to do on the iPhone and with your Apple account, step by step | New |
| **Completion**, live errors, Quick Help and rename know the iOS SDK, SwiftUI included | Works |
| **iPhone tweaks**: a template in Swift or Objective-C, and Build makes the .deb, without Theos. Run adds it to an app inside XLauncher and opens that app | Works with a test app on one iPhone |
| **Other languages**: File > Add Code In adds C, C++, Objective-C or Rust to an app, ready to call from Swift | Builds; not run on an iPhone yet |
| **Updates**: XIDE says when a new release is out; Help > Check for Updates installs it | New: needs a public repository |
| **Previews**: SwiftUI screens drawn beside the code, without a phone. They use an open copy of SwiftUI, so some things look different from a real iPhone | A new app: 88 s the first time, then 0.7 s per change on one PC |
| **Your work stays**: closing saves the open files and the next start opens the project again. Both can be turned off in Settings | New |
| **Agent mode**: Claude Code, Codex or opencode in XIDE's terminal can build your app and try it on the iPhone. It is off until you turn it on, and gets only the app you are making unless you allow more | New |
| **Make iOS Project** and **Create Xcode Project** in the Product menu turn a package or Xcode project into an xtool project, and back | New |
| **Terminal** beside the console, 13 more editor themes, English and Italian | Works |
| **Faster** file selection and split editor than the version it is based on ([numbers](docs/xide/BATCH-0.md)) | Measured |

The editor, debugger, source control, tests, coding assistant and the rest come from Ycode: [what works there](docs/YCODE-README.md#what-works-today).

## Pictures

**The setup, step by step.** One button does the work and stops where only you can go on. The last picture is the guide behind **Show Me How**.

<img src="docs/xide/images/setup.png" width="800" alt="Five states of the iPhone setup, from system packages to XLauncher, and the iPhone guide">

**A new project**, and **a tweak** with its guide page:

<img src="docs/xide/images/templates.png" width="330" alt="The seven kinds of iPhone project"> <img src="docs/xide/images/tweak.png" width="460" alt="A tweak's code beside the guide page on tweaks">

**A preview** beside the code, without a phone:

<img src="docs/xide/images/preview.png" width="800" alt="A new iPhone app's code with its SwiftUI preview in an iPhone frame">

## Install

You need a PC (x86-64) with Linux (Ubuntu 22.04 or later, Debian 12, Fedora or Arch) or with Windows 11, a cable and an Apple account. A free one is enough.

1. Run one line. (While this repository is private, the line finds nothing: take the package from the release page.)

   **Linux**, in a terminal. It needs no administrator rights:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/Xmilon/XIDE/main/install.sh | sh
   ```

   **Windows 11**, in PowerShell. It needs no administrator rights either:

   ```powershell
   irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1 | iex
   ```

2. Open **XIDE** from your apps and open a project. The first one shows the iPhone setup.
3. Press **Set Up**. It does the rest and waits where only you can go on (**Show Me How** explains each step):
   - on Linux, give your PC's password once, for system packages. On Windows, allow the installation once (Windows names it Windows Command Processor): Microsoft's C++ build tools (about 7 GB), Git and LLVM. Later press **Agree** in the Apple Devices app, which XIDE opens
   - download Xcode 27.2 (the `.xip` file) from Apple into your Downloads folder, and leave the file as it is
   - sign in with the email and password of your Apple account
   - on the iPhone, tap **Trust** and turn on **Developer Mode**
4. If the project is not an xtool project yet, choose **Product > Make iOS Project**.
5. Choose your iPhone at the top of the window and press **Run**.

To update, run the same line again. To remove XIDE from Linux, which keeps your projects, settings and sign-in:

```sh
curl -fsSL https://raw.githubusercontent.com/Xmilon/XIDE/main/install.sh | sh -s -- remove
```

To remove it from Windows, which keeps them too:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1))) remove
```

## Windows

XIDE runs on Windows 11 (x86-64) as a normal program. Tried in a virtual machine, with a real iPhone:

<img src="docs/xide/images/windows.png" width="800" alt="XIDE on Windows 11, stopped at a breakpoint in a Swift program">

- Editor, completion and live errors, build, run, debugger, source control and terminal (PowerShell), with Swift packages for Windows.
- The iOS SDK, taken from Apple's Xcode download in about 3 minutes.
- An iPhone app with a widget, a resource, SwiftUI's and Foundation's macros and a package from GitHub, built there and run on the iPhone inside XLauncher.

**Does not work at the moment:** signing in to an Apple account. Apple answered every real try so far with error 503 ("busy or refused") before it checked the password. New sign-ins on Linux can fail the same way: XIDE uses xtool there, and [xtool users report it](https://github.com/xtool-org/xtool/issues/538). Without a sign-in XIDE cannot sign apps and install them on an iPhone; running them inside XLauncher, once that is on the iPhone, needs no sign-in. Do not try again and again: that can lock an Apple account.

**Not tried yet:** installing a signed app from Windows; the setup's buttons for the C++ build tools, Git and Swift (the one for LLVM worked); Apple's own USB service (the test reached the iPhone through Linux); a PC with its own graphics card.

**Not there yet:** Xcode projects, app groups, SwiftUI previews, iPhone sound, Ycode's simulator and screen reader support.

## If something goes wrong

| Problem | Try this |
|---|---|
| The install line downloads nothing | The repository is private, or GitHub cannot be reached |
| Windows: XIDE does not find the iPhone | Open the Apple Devices app once and accept its licence: Apple's service for iPhones does not run before that. Then connect the iPhone and tap **Trust** |
| Windows warns about an unknown publisher | XIDE is not signed with a paid certificate. The install line checks that the download is complete |
| The setup keeps waiting for Xcode | The `.xip` file has to be complete, in your Downloads folder, and not unpacked |
| "No iPhone is connected" | Plug it in, unlock it and tap **Trust** |
| The iPhone is not ready, or has no Developer Mode | Settings > Privacy & Security > **Developer Mode**. The iPhone restarts |
| "Untrusted Developer" on the iPhone | Settings > General > **VPN & Device Management**, tap your account and trust it |
| "The iPhone has not answered for a while" | Unlock it and answer any question on its screen |
| "The iPhone's app service does not answer" | Restart the iPhone, then try again |
| An app no longer opens after a week | Its 7 days are over: press **Run** again. For XLauncher, see [its README](https://github.com/Xmilon/XLauncher#if-something-goes-wrong). Do not delete an app to fix this: that deletes its data |
| "xtool 2 ... was not found" | Xcode projects need the 2.0 beta from [xtool's releases](https://github.com/xtool-org/xtool/releases), in your PATH as `xtool2` |

## Good to know

- **A free Apple account means 3 apps and 7 days.** The iPhone keeps up to three of your own apps at a time, XLauncher included, and each has to be renewed every 7 days. To use no place, run your app inside XLauncher: choose your iPhone **(in XLauncher)** as the destination. Widgets and extensions do not work there.
- **Apple's Xcode licence forbids using its SDK on computers that are not Apple's.** Building iPhone apps needs that SDK. XIDE does not contain it: you download it from Apple yourself, and whether you use it this way is your decision.
- **Your sign-in stays on your PC.** On Linux xtool keeps it and XIDE stores no password or token. On Windows XIDE keeps the sign-in and its keys itself, sealed by Windows for your user; your email, name and teams are in a plain file, and the password is never stored. Signing in also needs device data from a server that is not Apple's. XIDE shows which one and asks first; that server does not get your password.
- **Agent mode prevents mistakes, not bad intent.** An agent in a terminal can run any command on your PC, and pictures of the iPhone's screen go to the agent's AI company. Touching the iPhone's picture pauses it, **Stop** ends its access, and iOS updates are always blocked.
- **iOS updates can break this.** Wait a few days before updating if you depend on it.
- **XIDE is independent.** It contains no Apple code and is not affiliated with or endorsed by Apple Inc.

## For developers

You need Swift 6.4 and Rust, and nasm for faster video. On Linux SDL3 has to be installed to start the window.

```sh
swift build -c release --package-path ycode --product ycode-ide
cargo build --release --manifest-path phone/Cargo.toml
ycode/.build/release/ycode-ide
```

The second line builds `xide-phone`, which talks to the iPhone. On Windows `packaging\xide\build-windows.ps1` builds everything and makes the package. Before a release, `packaging/xide/templates-check.sh` (Windows: `templates-check.ps1`) builds every type of new project. The sources keep saying Ycode, so that its updates merge.

- [Ycode's README](docs/YCODE-README.md): building, tests, simulators, architecture
- [AGENTS.md](AGENTS.md) and [CONTRIBUTING.md](CONTRIBUTING.md): the clean-room rules, for people and AI agents
- [Documentation](docs/README.md)

## Thanks

XIDE is based on [Ycode](https://github.com/MarcoDotIO/Ycode) by MarcoDotIO and its contributors, which is most of what you see. On Linux apps are built and signed with [xtool](https://github.com/xtool-org/xtool), the iPhone is reached with [idevice](https://github.com/jkcoxson/idevice), its picture is decoded with [OpenH264](https://github.com/cisco/openh264), and the terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). All others are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Licensed under the [MIT License](LICENSE), as Ycode is. Xcode, iOS and iPhone are trademarks of Apple Inc.
