# Running an app inside XLauncher from a PC

XLauncher is an iPhone app that keeps and runs other apps inside itself. An app opened this way takes none of the places
that a free Apple account has for apps of its own. This page says how a PC on the cable can install an app there, open
it, read what it prints and end it. It names files and behaviour only.

## XLauncher's files

XLauncher's bundle ID is `com.example.XLauncher`, with xtool's `XTL-<account>.` before it when xtool installed it.
Its container is reachable through the house arrest service (vend *container*, not documents). Paths below start at that
container.

| Path | Meaning |
|---|---|
| `/Library/XLauncher/debug` | Exists while **Debug mode** is on. Without it, XLauncher ignores files from the PC |
| `/Library/XLauncher/developer` | Exists while **Developer** is on. Without it, there is no output file |
| `/Documents/Debug/` | Where a PC leaves an app to install. It may not exist yet |
| `/Documents/Debug/<name>.ipa` | An app to install. XLauncher deletes it after it tried, whether or not that worked |
| `/Documents/Debug/open` | UTF-8 text without a line end: the file name of the `.ipa` to open once it is installed. XLauncher deletes it when it reads it |
| `/Documents/Applications/<any>.app/` | An installed app, with its `Info.plist` |
| `/Documents/Applications/<any>.app/LCAppInfo.plist` | XLauncher's settings for it. `LCContainers` is an array of dictionaries; `folderName` of the first is the app's data folder |
| `/Documents/Data/Application/<folderName>/Library/XLauncher-output.log` | What the app writes to stdout and stderr. Emptied each time the app opens |
| `/Documents/Data/Application/<folderName>/Library/XLauncher-memory.txt` | Written again every 2 seconds while the app runs. Not written while iOS has paused the app |

The user turns the switches on in XLauncher: Settings, Developer; then Developer tools, Debug mode.

## Installing and opening

1. Leave the `.ipa` (a zip archive with `Payload/<Name>.app/`) under a name that does not end in `.ipa`, then rename it, so
   that XLauncher never sees half a file.
2. Write `open`.
3. Launch XLauncher, ending the one that runs. It looks at the folder only when it comes to the front. This closes every
   other app that is open inside it. The iPhone has to be unlocked.
4. XLauncher signs the app itself, so the `.ipa` need not be signed. An app with the same bundle ID is updated and keeps
   its data. Then it opens the app.

XLauncher can start itself again at once, so the launch request may end with an error that contains the code 10004
although XLauncher opens. That is not a failure.

A new app is silent the first time. XLauncher turns the output and memory files on for an app by leaving
`XLauncher-developer.plist` in the app's `Library` folder, which it does each time it comes to the front, but only when that
folder exists; and it exists only after the app has opened once. So when the `.ipa` is gone, the app's `Library` exists and
`XLauncher-developer.plist` is not in it, the app opened without either file. Doing all of this once more, from the copy on,
opens it with both.

There is no answer file. The app has opened when its output file or its memory file has another modification time than
before the launch (or is new). When the `.ipa` is gone and neither has changed for a while, XLauncher could not install or
open it, and shows why on the iPhone. When the `.ipa` is still there after a long time, XLauncher is waiting for
something, such as its certificate.

A PC that gives up has to delete the `.ipa` and `open`, so that nothing is installed later that the user was told had
failed.

## Adding a tweak to an app

A tweak is a `.deb` package that XLauncher adds to one app that it already has. It needs Debug mode and the certificate.

| Path | Meaning |
|---|---|
| `/Documents/Debug/<name>.deb` | The package. XLauncher deletes it after it tried |
| `/Documents/Debug/tweak-request.json` | The request. XLauncher deletes it when it reads it |
| `/Documents/Debug/tweak-answer.json` | The answer, written in one step |

The request is a JSON object of strings: `id`, any text that is new each time; `action`, here `install`; `app`, the name of the
app's folder in `/Documents/Applications`, with `.app`; `file`, the name of the package in `/Documents/Debug`.

1. Find the app by its bundle ID. When XLauncher does not have it, there is nothing to ask for.
2. Delete an old answer, leave the package, then leave the request under another name and rename it.
3. Launch XLauncher as for an `.ipa`. It signs the tweak, adds it, writes the answer and then opens the app. A tweak with the
   same package name is replaced.
4. The answer has the same `id` (ignore another one), `error` (a string; missing or null when it worked), `warnings` and
   `log` (arrays of strings). After an error the app does not open.

The app has opened when one of its two files changed, as above, and the rule about silent apps holds here too: an app that
was installed but never opened is silent the first time. When the answer has no error and the app does not open, the tweak is
likely to blame: it stays in the app until the user turns it off in XLauncher, in the app's settings.

A PC that gives up deletes the package, the request and the answer.

## Output

The output file grows while the app runs. When it is smaller than what was read, the app opened again: read it from the
start. Lines can arrive in pieces, also in the middle of a UTF-8 character.

## Processes

Apps inside XLauncher usually run in a helper process, `LiveProcess`, whose program is inside XLauncher's own app folder
(`PlugIns`); some run in XLauncher's main process. An app that iOS paused stops writing the memory file and is still open.
Only a missing process means that it ended.

Ending every process whose program is inside XLauncher's app folder ends the app, XLauncher and everything else open in
it.

## Evidence

Level 1, open source: XLauncher's own source and developer documentation (AGPL-3.0), read for these facts. No code was
taken from it; whoever implements this page reads only this page. Checked on an iPhone with iOS 27.
