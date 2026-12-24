"""Reads the string literals of Swift sources (the lexer of check-italian.py)."""
import itertools
import re

IDENT = re.compile(r"[A-Za-z_]\w*")


class Literal:
    """One literal: its alternatives as strings-table keys, where it is, and the code around it."""

    def __init__(self, keys, line, start, end):
        self.keys, self.line, self.start, self.end = keys, line, start, end
        self.before = self.after = ""


def literals(src):
    """Every string literal of a Swift source; "a" + "b" is one literal."""
    code = list(src)  # the source with comments and literals blanked, for context
    found = _scan(src, 0, len(src), code)[0]
    code = "".join(code)
    out = []
    for lit in found:
        if out and re.fullmatch(r"\s*\+\s*", code[out[-1].end:lit.start]):
            prev = out[-1]
            prev.keys = [a + b for a in prev.keys for b in lit.keys][:16]
            prev.end = lit.end
        else:
            out.append(lit)
    for lit in out:
        lit.before, lit.after = code[max(0, lit.start - 160):lit.start], code[lit.end:lit.end + 60]
    return out


def _scan(src, i, stop, code, closing=None):
    found, depth = [], 0

    def blank(a, b):
        for k in range(a, b):
            if code[k] != "\n":
                code[k] = " "

    while i < stop:
        ch = src[i]
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = stop if j < 0 else j
            blank(i, j)
            i = j
        elif src.startswith("/*", i):
            level, j = 1, i + 2
            while level and j < stop:
                if src.startswith("/*", j):
                    level, j = level + 1, j + 2
                elif src.startswith("*/", j):
                    level, j = level - 1, j + 2
                else:
                    j += 1
            blank(i, j)
            i = j
        elif ch == '"' or (ch == "#" and re.match(r'#+"', src[i:i + 8])):
            lit, inner, j = _literal(src, i, stop, code)
            blank(i, j)
            found.append(lit)
            found += inner
            i = j
        elif closing and ch in "([{":
            depth, i = depth + 1, i + 1
        elif closing and ch in ")]}":
            if depth == 0:
                return found, i
            depth, i = depth - 1, i + 1
        else:
            i += 1
    return found, i


ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}


def _literal(src, i, stop, code):
    start = i
    hashes = 0
    while src[i] == "#":
        hashes, i = hashes + 1, i + 1
    quote = '"""' if src.startswith('"""', i) else '"'
    i += len(quote)
    end, escape = quote + "#" * hashes, "\\" + "#" * hashes
    parts, text, inner = [], "", []
    while i < stop and not src.startswith(end, i):
        if src.startswith(escape, i):
            i += len(escape)
            if src[i] == "(":
                nested, j = _scan(src, i + 1, stop, code, closing=True)
                parts.append([text])
                text = ""
                choices = _choices(src[i + 1:j])
                parts.append(choices or ["%@"])
                if not choices:
                    inner += nested
                i = j + 1
            elif src[i] == "u":
                j = src.index("}", i)
                text += chr(int(src[i + 2:j], 16))
                i = j + 1
            elif src[i] == "\n":  # a line continuation
                i += 1
            else:
                text += ESCAPES.get(src[i], src[i])
                i += 1
        else:
            text += "%%" if src[i] == "%" else src[i]
            i += 1
    parts.append([text])
    i += len(end)
    keys = ["".join(p) for p in itertools.islice(itertools.product(*parts), 16)]
    if quote == '"""':
        lines = keys[0].split("\n")
        indent = len(lines[-1]) if lines and not lines[-1].strip() else 0
        keys = ["\n".join(l[indent:] for l in k.split("\n")[1:-1]) for k in keys]
    return Literal(keys, src.count("\n", 0, start) + 1, start, i), inner, i


def _choices(expression):
    """The literals of an interpolated 'condition ? "a" : "b"' (plurals); None for anything else."""
    m = re.fullmatch(r'.*?\?\s*"([^"\\]*)"\s*:\s*(?:"([^"\\]*)"|(.*))', expression, re.S)
    if not m or re.search(r'"', re.split(r'\?\s*"', expression, maxsplit=1)[0]) and "==" not in expression:
        return None
    if m.group(2) is not None:
        return [m.group(1).replace("%", "%%"), m.group(2).replace("%", "%%")]
    rest = _choices(m.group(3))
    return [m.group(1).replace("%", "%%")] + rest if rest else None
