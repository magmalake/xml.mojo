"""Parses each file named in a list and prints what the parser reported, for
`tools/xmlconf.py` to compare with expat's reading of the same files."""

from std.sys import argv

from xml import (
    EVENT_END,
    EVENT_EOF,
    EVENT_PI,
    EVENT_SKIPPED,
    EVENT_START,
    EVENT_TEXT,
    XmlReader,
)


def _quoted(s: String) -> String:
    return (
        s.replace("\\", "\\\\")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def _dump(path: String) raises -> String:
    var data = open(path, "r").read_bytes()
    var r = XmlReader(data=Span(data))
    var out = String()
    var text = String()
    while True:
        var ev = r.next()
        if ev.kind == EVENT_TEXT:
            text += ev.text
            continue
        if ev.kind == EVENT_PI or ev.kind == EVENT_SKIPPED:
            continue
        if text:
            out += "T " + _quoted(text) + "\n"
            text = String()
        if ev.kind == EVENT_START:
            out += "S " + ev.name + "\n"
            for a in ev.attrs:
                out += "A " + a.name + "=" + _quoted(a.value) + "\n"
        elif ev.kind == EVENT_END:
            out += "E " + ev.name + "\n"
        elif ev.kind == EVENT_EOF:
            return out^


def main() raises:
    var files = open(String(argv()[1]), "r").read()
    for line in files.split("\n"):
        if line.byte_length() == 0:
            continue
        var path = String(line)
        print("@@", path)
        try:
            print("OK\n" + _dump(path), end="")
        except e:
            print("ERR", _quoted(String(e)))
