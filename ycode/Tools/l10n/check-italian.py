#!/usr/bin/env python3
"""Fails when an English text of the interface has no Italian entry, or when
an entry's placeholders differ from its key's.

    python3 -I ycode/Tools/l10n/check-italian.py [--list]

It reads every string literal of the interface's sources (extract.py), drops
what cannot be interface text by its form or by the code around it, and
expects the rest in it.lproj/Localizable.strings or, word for word, in
not-interface.txt. --list prints the missing keys as strings-table lines.

What it cannot see: a text of lower-case words only (it looks like a command
or a test's target name; the ones shown are in the table anyway), a text put together at run time from parts (each part is
checked, the order of the words is not), texts from other programs (git,
compilers, xtool), the files in SKIPPED, and whether a view really passes a
text through tr(). Run the app with XIDE_L10N_LOG=<file> in Italian to get
the texts it asked for in vain.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from extract import literals  # noqa: E402

ROOT = os.path.normpath(os.path.join(HERE, "../../.."))
SOURCES = os.path.join(ROOT, "ycode/Sources")
TOOLKIT = os.path.join(ROOT, "frameworks/swiftui/Sources/SwiftUI")
TABLE = os.path.join(SOURCES, "ycode-ide/Languages/it.lproj/Localizable.strings")

# Whole modules, then single files of modules that are not interface.
MODULES = ["ycode-ide", "YcodeIDEShell", "YcodeIDECore"]
FILES = """YcodeAppleID/AppleIDSignInModel YcodeAppleID/AppleIDAnswers YcodeAppleID/AnisetteServers
YcodeDeviceModel/DeviceCommands YcodeDeviceModel/HubSidebarModel YcodeSimControl/SharePanelModel
YcodeSimControl/SharePopoverSpec YcodeSimControl/Fleet/FleetHub YcodeSimFeatures/NetInspectorCore
YcodeSimFeatures/NetInspect YcodeSimFeatures/SimFeatures YcodeAssistant/Core YcodeAssistant/Conversation
YcodeProvisioning/ProvisioningTexts YcodeXcodebuild/DistributionValues YcodeSimShare/ShareModel
YcodeRemoteViewer/DeviceWindowFrame YcodeSyntax/TypingRules""".split()
TOOLKIT_FILES = """Containers/FileDialog Containers/Presentation Controls/EditingPanels App/MenuBar App/WindowButtons
Accessibility/Accessibility""".split()

# Not read, and why.
SKIPPED = {
    "names from Interface Builder files and their attributes (kept in English)":
        "IBAttributesCatalog IBLibraryCatalog IBInspectorModel IBValueEditing IBInsertTemplates IBOutlineNames LibraryItems",
    "build setting, build rule, capability and file type names (kept in English)":
        "BuildSettingsTable CapabilityBadges CapabilityPayloads SystemBuildRules FileTypeRoles SDKPlatforms",
    "answers to AI agents and the files that connect them (English for every agent)": "AgentModeModel",
    "code and files XIDE writes":
        "ProjectGenerator ProjectGenerator+Libraries ProjectGenerator+Apps ProjectGenerator+Games ProjectGenerator+PhoneKinds ProjectRecipe IOSAppTemplate "
        "TemplateContents TargetTemplates InterfaceBuilderFiles HostSetupScript PreviewRenderer",
    "build output": "BuildLogTitles",
    "theme and logo data": "EditorTheme EditorTheme+More LanguageLogoData",
    "command line tools, file readers and test support":
        "AXFixtureSource RuntimeAssetQuery AppleArchiveReader RuntimeDownloadCLI RuntimeArchiveExpander ImageHeaderInfo "
        "HeadsetSetup HeadsetSwitch EditorBench DistributionWalkSupport",
}
SKIP = {name for names in SKIPPED.values() for name in names.split()}

# The code before a literal that is an identifier, a pattern or a file name.
IDENTIFIER = re.compile(
    r"(\bsay|\bprint|fatalError|precondition|assert\w*|shellTarget|systemName:|systemImage:|environment|hasPrefix|hasSuffix|contains"
    r"|(?<![.\w])id:|(?<![.\w])target:|(?<![.\w])symbol:|Logger|NSRegularExpression|(?<![.\w])pattern:|accessibilityIdentifier|components\(separatedBy:|(?<![.\w])forKey:|(?<![.\w])key:|(?<![.\w])named:"
    r"|defaultFilename:|URL\(string:|(?<![.\w])selector:|(?<![.\w])action:|firstIndex\(of:|range\(of:|git\w*\(\[?|\.write\(|\.custom\()\s*\(?\[?$")
# The form of code, markup, commands, keys, colours, patterns and console output.
CODE = re.compile(
    r"</|<\w+ |=\"|--[a-z]|&&|\t|^[a-z][\w ]*$|\$\{|\n.*\n.*\n|^[%@\W\d]*$|^\S+\.(png|swift|json|plist|xc\w+)$|^[a-z]+ [a-z]+ %@$"
    r"|^(?:XIDE|%@): .*\n$|^ycode|INFOPLIST|^#[0-9A-F]{6}$|=%@|^\w+=\S*$", re.S)
SPECIFIER = re.compile(r"%%(@|\.?\d*\.?\d*(?:l*[dux]|f)\b)(?!%)")  # of String(format:)
PLACEHOLDER = re.compile(r"%(?:(\d+)\$)?\^?@")


def keys_of(path, every):
    """The keys of a source that may be interface text; `every` gets all its literals."""
    with open(path, encoding="utf-8") as f:
        found = literals(f.read())
    for l in found:
        every.update(SPECIFIER.sub("%@", k) for k in l.keys)
        before = l.before.rstrip()
        if before.endswith("InspectorRow(key:"):  # the row's label
            before = ""
        if IDENTIFIER.search(before) or re.search(r"(==|!=|~=|\bcase)$", before) or re.match(r"\s*(==|!=)", l.after):
            continue
        if re.search(r"[\w)\]?]\[$", before) and l.after.startswith("]"):
            continue
        for key in l.keys:
            words = key.replace("%@", " ").replace("%%", " ").strip()
            if not re.search("[A-Za-z]{2}", words) or not (re.match(r"\W*[A-Z]", words) or " " in words or re.search(r"%@ [a-z]{3}", key)):
                continue
            if re.match(r"^[\w./:-]+$", words) and (re.search(r"[a-z][A-Z]|[_/]|\d", words) or words.isupper()):
                continue
            # Three words in a row and a capital: a sentence, also with a command in it.
            if CODE.search(key) and not re.match(r"[A-Z]\w* [\w’]+ [\w’]+ .*[.…]$", key):
                continue
            yield SPECIFIER.sub("%@", key), l.line


def derived(key):
    """What the models make of a text at run time (KeyBindings, Preferences.Event)."""
    if " in Workspace" in key and key != " in Workspace":
        yield from (key.replace(" in Workspace", " in " + scope) for scope in ("Package", "Project"))
    if key in ("Close Workspace", "Workspace Settings…"):
        yield from (key.replace("Workspace", scope) for scope in ("Package", "Project"))
    if re.fullmatch("(Compile|Analyze|Preprocess|Assemble) File", key):
        yield key.replace("File", "“%@”")
    m = re.match(r"When (\w)(.*)", key)
    if m:
        yield m[1].upper() + m[2]


def sources():
    for m in MODULES:
        for folder, _, names in os.walk(os.path.join(SOURCES, m)):
            for n in sorted(names):
                # ShellDriver*: the scripted tours of the tests.
                if n.endswith(".swift") and "Driver" not in n and n[:-6] not in SKIP:
                    yield os.path.join(folder, n)
    yield from (os.path.join(SOURCES, f + ".swift") for f in FILES)
    yield from (os.path.join(TOOLKIT, f + ".swift") for f in TOOLKIT_FILES)


def read_table(path):
    """The entries of a .strings file, and the keys it has twice."""
    text = re.sub(r"/\*.*?\*/", "", open(path, encoding="utf-8").read(), flags=re.S)
    table, twice = {}, []
    for k, v in re.findall(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;', text, re.S):
        k, v = (re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t", "r": "\r"}.get(m[1], m[1]), s, flags=re.S) for s in (k, v))
        twice += [k] if k in table else []
        table[k] = v
    return table, twice


def placeholders(s):
    """The arguments a format uses, in key order (positions given or counted)."""
    out, at = [], 0
    for m in PLACEHOLDER.finditer(s.replace("%%", "")):
        at = int(m[1]) if m[1] else at + 1
        out.append(at)
    return sorted(out)


def stray(s):
    """A % that is neither %% nor a placeholder."""
    return "%" in PLACEHOLDER.sub("", s.replace("%%", ""))


def main():
    table, twice = read_table(TABLE)
    with open(os.path.join(HERE, "not-interface.txt"), encoding="utf-8") as f:
        ignored = {json.loads(l) for l in f if l.startswith('"')}
    where, every = {}, set()
    for path in sources():
        for key, line in keys_of(path, every):
            for k in (key, *derived(key)):
                where.setdefault(k, "%s:%d" % (os.path.relpath(path, ROOT), line))
                every.add(k)
    missing = [k for k in where if k not in table and k not in ignored]
    if "--list" in sys.argv:
        for k in missing:
            print('%s = "";  // %s' % (json.dumps(k, ensure_ascii=False), where[k]))
        return
    problems = ["no Italian: %s  (%s)" % (json.dumps(k, ensure_ascii=False), where[k]) for k in missing]
    problems += ["twice in the table: " + json.dumps(k, ensure_ascii=False) for k in twice]
    problems += ["both translated and in not-interface.txt: " + json.dumps(k, ensure_ascii=False) for k in ignored & set(table)]
    problems += ["empty: " + json.dumps(k, ensure_ascii=False) for k, v in table.items() if not v.strip()]
    problems += ["placeholders differ: %s = %s" % (json.dumps(k, ensure_ascii=False), json.dumps(v, ensure_ascii=False))
                 for k, v in table.items() if placeholders(k) != placeholders(v) or stray(k) or stray(v)]
    unused = [k for k in table if k not in every and k.rstrip(":") not in every]
    problems += ["not in the sources any more: " + json.dumps(k, ensure_ascii=False) for k in unused]
    for p in problems:
        print(p)
    print("%d texts in the sources, %d translated, %d not interface, %d problems"
          % (len(where), sum(k in table for k in where), sum(k in ignored for k in where), len(problems)))
    sys.exit(1 if problems else 0)


main()
