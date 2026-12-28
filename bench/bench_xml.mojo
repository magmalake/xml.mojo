"""MB/s and microseconds per document: `bench_xml <label> <file>...`."""

from std.sys import argv
from std.time import perf_counter_ns
from xml import Document, XmlReader, EVENT_EOF


def ev(s: String) raises -> Int:
    var r = XmlReader(s)
    var n = 0
    while True:
        var e = r.next()
        if e.kind == EVENT_EOF:
            return n
        n += e.name.byte_length() + e.text.byte_length() + len(e.attrs)


def tree(s: String) raises -> Int:
    return len(Document.parse(s))


def once(s: String, t: Bool, it: Int) raises -> Float64:
    var a = perf_counter_ns()
    var n = 0
    for _ in range(it):
        n += tree(s) if t else ev(s)
    var d = Float64(perf_counter_ns() - a) / Float64(it)
    if n == 0:
        print("?")
    return d


def main() raises:
    var tag = String(argv()[1])
    for i in range(2, len(argv())):
        var s = open(String(argv()[i]), "r").read()
        for t in range(2):
            var it = 1
            while once(s, t == 1, it) * Float64(it) < 1e8:
                it *= 2
            var v = List[Float64]()
            for _ in range(9):
                v.append(once(s, t == 1, it))
            sort(v)
            print(
                argv()[i],
                tag + (" tree" if t == 1 else " events"),
                Float64(s.byte_length()) / v[4] * 1e3,
                v[4] / 1e3,
                sep="\t",
            )
