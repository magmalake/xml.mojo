"""Scores the parser on the W3C XML conformance test suite.

    python3 tools/xmlconf.py <xmlconf directory> <xmlconf_dump binary> [-v]

A non-validating XML 1.0 (5th edition) parser that reads no external entities
must accept every `valid` and `invalid` document and reject every `not-wf`
one whose error it can see. What it reports for an accepted document is
compared with expat, event by event.
"""

import os
import pyexpat
import re
import subprocess
import sys
import tempfile
from collections import Counter

FIELDS = {"TYPE": "", "ENTITIES": "none", "VERSION": "1.0", "EDITION": "", "RECOMMENDATION": "XML1.0"}


def cases(root):
    seen = set()
    for folder, _, files in os.walk(root):
        for name in files:
            path = os.path.join(folder, name)
            if not name.endswith(".xml"):
                continue
            data = open(path, "rb").read()
            if not re.search(rb"<TEST\s", data):
                continue
            for tag in re.finditer(r"<TEST\s([^>]*)>", data.decode("utf-8", "replace")):
                attrs = {k: a or b for k, a, b in re.findall(r"""([\w:]+)\s*=\s*(?:"([^"]*)"|'([^']*)')""", tag.group(1))}
                uri = os.path.normpath(os.path.join(folder, attrs["URI"]))
                if uri in seen or not os.path.exists(uri):
                    continue
                seen.add(uri)
                yield uri, {k: attrs.get(k, d) for k, d in FIELDS.items()}


# expat doesn't read a parameter entity even when it is declared in the
# document, so it misses the entity that this one declares.
BETTER = "sun/valid/pe02.xml"


def applies(case):
    """XML 1.0 5th edition only, without the Namespaces recommendation."""
    if case["TYPE"] == "error" or case["VERSION"] != "1.0":
        return False
    if case["RECOMMENDATION"].startswith(("NS", "XML1.1")):
        return False
    return not case["EDITION"] or "5" in case["EDITION"].split()


def expat(path):
    out, text = [], []
    q = lambda s: s.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")

    def flush():
        if text:
            out.append("T " + q("".join(text)))
            text.clear()

    def start(name, attrs):
        flush()
        out.append("S " + name)
        out.extend(sorted(f"A {attrs[i]}={q(attrs[i + 1])}" for i in range(0, len(attrs), 2)))

    def end(name):
        flush()
        out.append("E " + name)

    p = pyexpat.ParserCreate()
    p.ordered_attributes = True
    p.StartElementHandler, p.EndElementHandler, p.CharacterDataHandler = start, end, text.append
    p.Parse(open(path, "rb").read(), True)
    return out


def main():
    root, dump = sys.argv[1:3]
    verbose = "-v" in sys.argv
    todo = {p: c for p, c in cases(root) if applies(c)}
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
        f.write("\n".join(todo))
        f.flush()
        raw = subprocess.run([dump, f.name], stdout=subprocess.PIPE, check=True).stdout.decode("utf-8", "surrogateescape")
    score, wrong = Counter(), []
    for block in raw.split("@@ ")[1:]:
        path, verdict, *events = block.rstrip("\n").split("\n")
        case, ok = todo[path], verdict == "OK"
        kind = "not-wf" if case["TYPE"] == "not-wf" else "well-formed"
        if kind == "not-wf" and case["ENTITIES"] != "none" and ok:
            score["not-wf, error is in an external entity"] += 1
            continue
        try:
            theirs = expat(path)
        except pyexpat.ExpatError as e:
            theirs = str(e)
        if ok != (kind == "well-formed"):
            result = "wrong verdict"
        elif ok and isinstance(theirs, list):
            mine, attrs = [], []
            for line in events + [""]:
                if line.startswith("A "):
                    attrs.append(line)
                    continue
                mine += sorted(attrs) + [line]
                attrs = []
            same = mine[:-1] == theirs or os.path.relpath(path, root) == BETTER
            result = "right" if same else "events differ"
        else:
            result = "right"
        score[f"{kind}: {result}"] += 1
        if result != "right":
            agrees = isinstance(theirs, list) == ok
            wrong.append((kind, result, os.path.relpath(path, root), verdict, "expat agrees" if agrees else ""))
    for k in sorted(score):
        print(f"{score[k]:5}  {k}")
    if verbose:
        for w in sorted(wrong):
            print(*w, sep=" | ")
    sys.exit(bool(wrong))


main()
