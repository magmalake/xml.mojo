"""`xml.reader` — a pull parser over an in-memory XML document.

`XmlReader.next()` hands back one `XmlEvent` at a time: a start tag (with its
attributes), an end tag, a run of text, a processing instruction, or end of
input. A self-closing tag produces a start *and* an end event, so a consumer
never has to special-case `<a/>`. CDATA sections come back as text; comments
and the document type declaration are checked and skipped. Text can arrive in
several events: around CDATA sections, comments and declared entities.

`&name;` for an entity declared outside the document, which this parser
doesn't read, comes back as `EVENT_SKIPPED`; if it is in an attribute, the event
comes before the start tag, whose value lacks it. An entity that can't have
been declared is an error.

Names are left as written (`ec2:item` stays `ec2:item`); `local_name` strips
a prefix when a consumer wants to ignore it.
"""

from .chars import is_space, prepare, to_utf8
from .scanner import (
    EVENT_END,
    EVENT_PI,
    EVENT_SKIPPED,
    EVENT_START,
    EVENT_TEXT,
    Scanner,
)


@fieldwise_init
struct Attr(Copyable, Movable):
    """One `name="value"` pair, value already entity-decoded."""

    var name: String
    var value: String


@fieldwise_init
struct XmlEvent(Copyable, Movable):
    var kind: Int
    """One of the `EVENT_` constants."""
    var name: String
    """The tag name for start and end events, the target of a processing
    instruction, the name of a skipped entity; empty otherwise."""
    var text: String
    """The decoded text for text events, the data of a processing
    instruction; empty otherwise."""
    var attrs: List[Attr]
    """The attributes of a start tag, in document order, then those the
    document type declaration gives a default."""


def is_blank(s: String) -> Bool:
    """True when `s` is only XML whitespace — the indentation between tags."""
    for c in s.as_bytes():
        if not is_space(c):
            return False
    return True


def local_name(name: String) -> String:
    """`ec2:item` → `item`; a name without a prefix is returned unchanged."""
    guard case .some(at) = name.find(":") else:
        return name
    return String(StringSpan(unsafe_from_utf8=name.as_bytes()[at + 1 :]))


struct XmlReader(Movable):
    """Pull parser over a document held in memory.

    The reader owns a copy of the bytes, so the source may go away. Call
    `next()` until it returns an `EVENT_EOF` event; a malformed document
    raises with the line and column where parsing stopped.
    """

    var _scan: Scanner

    def __init__(out self, doc: String) raises:
        """Reads a string, which is UTF-8 whatever its XML declaration says."""
        self._scan = Scanner(prepare(doc.as_bytes()))

    def __init__(out self, *, data: Span[UInt8, _]) raises:
        """Reads a file's or a response's bytes: UTF-8, UTF-16, ISO-8859-1 or
        US-ASCII, by the byte order mark or the XML declaration."""
        self._scan = Scanner(prepare(Span(to_utf8(data))))

    def depth(self) -> Int:
        """How many elements are open at the current position."""
        return self._scan.depth()

    def next(mut self) raises -> XmlEvent:
        self._scan.advance()
        ref s = self._scan
        var ev = XmlEvent(s.kind, String(), String(), List[Attr]())
        if s.kind == EVENT_TEXT:
            ev.text = s.string(s.text)
        elif s.kind == EVENT_START:
            ev.name = s.string(s.name)
            if len(s.attrs) > 0:
                ev.attrs.reserve(len(s.attrs))
                for a in s.attrs:
                    ev.attrs.append(Attr(s.string(a.name), s.string(a.value)))
        elif s.kind == EVENT_END or s.kind == EVENT_SKIPPED:
            ev.name = s.string(s.name)
        elif s.kind == EVENT_PI:
            ev.name = s.string(s.name)
            ev.text = s.string(s.text)
        return ev^
