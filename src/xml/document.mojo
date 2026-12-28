"""`xml.document` — a small read-only tree.

API responses are read by *path*: "every
`reservationSet/item/instancesSet/item`, and under each its `instanceType`".
That is awkward over a pull parser and natural over a tree, so `Document`
builds one — but flat, as an array of nodes that refer to each other and to
the document by number, rather than as recursive structs. Names, attributes
and text stay where they are in the document until asked for.

A node is an element. Its text is that of its direct text children, joined.
An element that has child elements and otherwise only white space, which is
how documents are indented, has no text.

```mojo
var doc = Document.parse(body)
for item in doc.find_all(doc.root(), "reservationSet/item/instancesSet/item"):
    print(doc.child_text(item, "instanceId"), doc.find_text(item, "instanceState/name"))
```

Path segments match the *local* name, so a namespace prefix on the document
side never has to be spelled out. `*` matches any element.
"""

from .chars import is_space, prepare, to_utf8
from .scanner import (
    AttrPiece,
    EVENT_END,
    EVENT_EOF,
    EVENT_SKIPPED,
    EVENT_START,
    EVENT_TEXT,
    Piece,
    Scanner,
)


comptime NO_NODE = -1


@fieldwise_init
struct _Node(TrivialRegisterPassable):
    var name: Piece
    var local: Int
    """How many bytes of the name are prefix and colon."""
    var parent: Int
    var first_child: Int
    var next_sibling: Int
    var first_text: Int
    var attrs: Int
    var attr_count: Int


@fieldwise_init
struct _Text(TrivialRegisterPassable):
    var piece: Piece
    var next: Int


@fieldwise_init
struct _Open(TrivialRegisterPassable):
    """What building needs to know about an element that is still open."""

    var node: Int
    var last_child: Int
    var last_text: Int
    var blank: Bool


struct Document(Movable, Sized):
    var _scan: Scanner
    """Done scanning; owns the bytes everything else points into."""
    var _nodes: List[_Node]
    var _texts: List[_Text]
    var _attrs: List[AttrPiece]

    def __init__(out self, var scan: Scanner) raises:
        self._scan = scan^
        # Most responses have a tag every 30 bytes or so.
        var guess = len(self._scan.src) // 64 + 4
        self._nodes = List[_Node](capacity=guess)
        self._texts = List[_Text](capacity=guess)
        self._attrs = List[AttrPiece]()
        self._build()

    @staticmethod
    def parse(doc: String) raises -> Document:
        """Parses a whole document. Raises on malformed XML."""
        return Document(Scanner(prepare(doc.as_bytes())))

    @staticmethod
    def parse(*, data: Span[UInt8, _]) raises -> Document:
        """Parses a document's bytes: UTF-8, UTF-16, ISO-8859-1 or US-ASCII,
        by the byte order mark or the XML declaration."""
        return Document(Scanner(prepare(Span(to_utf8(data)))))

    def _build(mut self) raises:
        var open = List[_Open]()
        while True:
            self._scan.advance()
            var kind = self._scan.kind
            if kind == EVENT_START:
                self._add_element(open)
            elif kind == EVENT_END:
                var done = open.pop()
                ref node = self._nodes[done.node]
                if done.blank and node.first_child != NO_NODE:
                    node.first_text = -1
            elif kind == EVENT_TEXT:
                self._add_text(open[len(open) - 1])
            elif kind == EVENT_SKIPPED:
                raise Error(
                    "xml: document needs entity &",
                    self._scan.string(self._scan.name),
                    ";, which is not declared in it",
                )
            elif kind == EVENT_EOF:
                return

    @always_inline
    def _add_element(mut self, mut open: List[_Open]):
        var id = len(self._nodes)
        var name = self._scan.name
        var p = self._scan.pointer(name)
        var local = 0
        for k in range(name.len):
            if p.unsafe_offset(k)[] == 58:
                local = k + 1
                break
        var parent = NO_NODE
        if len(open) > 0:
            ref up = open[len(open) - 1]
            parent = up.node
            if up.last_child == NO_NODE:
                self._nodes[parent].first_child = id
            else:
                self._nodes[up.last_child].next_sibling = id
            up.last_child = id
        var count = len(self._scan.attrs)
        self._nodes.append(
            _Node(
                name=name,
                local=local,
                parent=parent,
                first_child=NO_NODE,
                next_sibling=NO_NODE,
                first_text=-1,
                attrs=len(self._attrs),
                attr_count=count,
            )
        )
        for k in range(count):
            self._attrs.append(self._scan.attrs[k])
        open.append(_Open(id, NO_NODE, -1, True))

    @always_inline
    def _add_text(mut self, mut up: _Open):
        var piece = self._scan.text
        if piece.len == 0:
            return
        if up.blank:
            var p = self._scan.pointer(piece)
            for k in range(piece.len):
                if not is_space(p.unsafe_offset(k)[]):
                    up.blank = False
                    break
        var id = len(self._texts)
        self._texts.append(_Text(piece, -1))
        if up.last_text < 0:
            self._nodes[up.node].first_text = id
        else:
            self._texts[up.last_text].next = id
        up.last_text = id

    def __len__(self) -> Int:
        """Number of elements in the document."""
        return len(self._nodes)

    def root(self) -> Int:
        return 0

    def name(self, node: Int) -> String:
        """The element's name as written, prefix included."""
        return self._scan.string(self._nodes[node].name)

    def text(self, node: Int) -> String:
        """The element's own text, entity-decoded."""
        var t = self._nodes[node].first_text
        if t < 0:
            return String()
        var out = self._scan.string(self._texts[t].piece)
        t = self._texts[t].next
        while t >= 0:
            out += self._scan.string(self._texts[t].piece)
            t = self._texts[t].next
        return out^

    def parent(self, node: Int) -> Int:
        return self._nodes[node].parent

    def _attr_at(self, node: Int, name: StringSpan) -> Int:
        var start = self._nodes[node].attrs
        for k in range(start, start + self._nodes[node].attr_count):
            if self._equals(self._attrs[k].name, 0, name):
                return k
        return -1

    def attr(self, node: Int, name: String, default: String = "") -> String:
        var k = self._attr_at(node, name)
        return default if k < 0 else self._scan.string(self._attrs[k].value)

    def has_attr(self, node: Int, name: String) -> Bool:
        return self._attr_at(node, name) >= 0

    def children(self, node: Int) -> List[Int]:
        var out = List[Int]()
        var c = self._nodes[node].first_child
        while c != NO_NODE:
            out.append(c)
            c = self._nodes[c].next_sibling
        return out^

    def _equals(self, piece: Piece, skip: Int, s: StringSpan) -> Bool:
        var n = piece.len - skip
        if n != s.byte_length():
            return False
        var a = self._scan.pointer(piece).unsafe_offset(skip)
        var b = s.unsafe_ptr()
        for k in range(n):
            if a.unsafe_offset(k)[] != b.unsafe_offset(k)[]:
                return False
        return True

    def _matches(self, node: Int, segment: StringSpan) -> Bool:
        ref n = self._nodes[node]
        return self._equals(n.name, n.local, segment) or segment == "*"

    def child(self, node: Int, name: String) -> Int:
        """The first child with local name `name`, or `NO_NODE`."""
        var c = self._nodes[node].first_child
        while c != NO_NODE:
            if self._matches(c, name):
                return c
            c = self._nodes[c].next_sibling
        return NO_NODE

    def child_text(
        self, node: Int, name: String, default: String = ""
    ) -> String:
        var c = self.child(node, name)
        return default if c == NO_NODE else self.text(c)

    def find_all(self, node: Int, path: String) -> List[Int]:
        """Every element reached from `node` by the `/`-separated `path`.

        Each segment steps down one level and matches *all* children of that
        name, so `a/b` yields every `b` under every `a`, in document order.
        """
        var frontier: List[Int] = [node]
        for seg in path.split("/"):
            if seg.byte_length() == 0:
                continue
            var next = List[Int]()
            for f in frontier:
                var c = self._nodes[f].first_child
                while c != NO_NODE:
                    if self._matches(c, seg):
                        next.append(c)
                    c = self._nodes[c].next_sibling
            frontier = next^
        return frontier^

    def find(self, node: Int, path: String) -> Int:
        """The first element `find_all` would return, or `NO_NODE`."""
        var all = self.find_all(node, path)
        return all[0] if len(all) > 0 else NO_NODE

    def find_text(
        self, node: Int, path: String, default: String = ""
    ) -> String:
        var f = self.find(node, path)
        return default if f == NO_NODE else self.text(f)
