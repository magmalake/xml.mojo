"""`xml.scanner` — the parser itself, behind `XmlReader` and `Document`.

`Scanner.advance()` moves to the next event and leaves it in the scanner's
fields as `Piece`s: positions in the document, so that a name, a value or a
run of text costs nothing until somebody asks for a `String`. Bytes that are
not in the document as such (decoded references, entity text) go to `extra`,
and positions past the document's end refer to it.

It is a non-validating XML 1.0 (fifth edition) processor that reads no
external entities. It enforces every well-formedness rule of the document
entity, the internal DTD subset included, and does what the specification
asks of such a processor with the declarations there: internal entities are
expanded, attribute defaults are filled in and attribute values normalised.
"""

from std.collections import Set

from .chars import (
    Bytes,
    append_bytes,
    append_utf8,
    ascii_name_class,
    decode_utf8,
    find_any,
    find_value_end,
    is_char,
    is_name_char,
    is_name_start,
    is_space,
    place,
    untracked,
)

comptime EVENT_START = 1
comptime EVENT_END = 2
comptime EVENT_TEXT = 3
comptime EVENT_EOF = 4
comptime EVENT_PI = 5
comptime EVENT_SKIPPED = 6

comptime _NESTING = 256
"""How deep entities may refer to each other."""
comptime _EXPANSION_FLOOR = 8 << 20
comptime _EXPANSION_FACTOR = 100
"""Entity text beyond the floor may be at most this many times the document:
nine short declarations can otherwise ask for gigabytes."""


@fieldwise_init
struct Piece(TrivialRegisterPassable):
    """`len` bytes at `at`, in the document or, past its end, in `extra`."""

    var at: Int
    var len: Int


@fieldwise_init
struct AttrPiece(TrivialRegisterPassable):
    var name: Piece
    var value: Piece


@fieldwise_init
struct _Entity(Movable):
    var text: List[UInt8]
    var external: Bool
    var unparsed: Bool
    var open: Bool


@fieldwise_init
struct _AttDef(Copyable, Movable):
    var name: String
    var tokens: Bool
    """Any type but CDATA: spaces are trimmed and collapsed."""
    var has_default: Bool
    var default: List[UInt8]
    var skipped: String
    """An entity the default needs and this parser hasn't read."""


@fieldwise_init
struct _Input(Copyable, Movable):
    """Where to go on after an entity."""

    var p: Bytes
    var n: Int
    var pos: Int
    var entity: Int
    var depth: Int


@always_inline
def _view(p: Bytes, n: Int) -> StringSpan[ImmUnsafeUntrackedOrigin]:
    return StringSpan(unsafe_from_utf8=Span(unsafe_ptr=p, length=n))


@always_inline
def _same(a: Bytes, b: Bytes, n: Int) -> Bool:
    for k in range(n):
        if a.unsafe_offset(k)[] != b.unsafe_offset(k)[]:
            return False
    return True


struct Scanner(Movable):
    var src: List[UInt8]
    var extra: List[UInt8]

    var kind: Int
    var name: Piece
    var text: Piece
    var attrs: List[AttrPiece]

    # The input being read: the document or, inside `inputs`, an entity.
    var _p: Bytes
    var _n: Int
    var _pos: Int
    var _inputs: List[_Input]

    var _stack: List[Piece]
    var _owes_end: Bool
    var _owes_start: Bool
    var _owed_name: Piece
    var _skipped: String
    """An entity this parser hasn't read, in an attribute of this tag."""
    var _seen_root: Bool
    var _seen_doctype: Bool
    var _started: Bool

    # From the document type declaration.
    var _standalone: Bool
    var _has_external: Bool
    """There may be declarations this parser hasn't read."""
    var _stop_declaring: Bool
    var _entities: List[_Entity]
    var _general: Dict[String, Int]
    var _parameter: Dict[String, Int]
    var _attdefs: Dict[String, List[_AttDef]]
    var _expanded: Int

    def __init__(out self, var src: List[UInt8]):
        """`src` is what `prepare` returned."""
        self.src = src^
        self.extra = List[UInt8]()
        self.kind = 0
        self.name = Piece(0, 0)
        self.text = Piece(0, 0)
        self.attrs = List[AttrPiece]()
        # SAFETY: `src` never grows, and moving a list keeps its storage.
        self._p = untracked(self.src.unsafe_ptr())
        self._n = len(self.src)
        self._pos = 0
        self._inputs = List[_Input]()
        self._stack = List[Piece]()
        self._owes_end = False
        self._owes_start = False
        self._owed_name = Piece(0, 0)
        self._skipped = String()
        self._seen_root = False
        self._seen_doctype = False
        self._started = False
        self._standalone = False
        self._has_external = False
        self._stop_declaring = False
        self._entities = List[_Entity]()
        self._general = Dict[String, Int]()
        self._parameter = Dict[String, Int]()
        self._attdefs = Dict[String, List[_AttDef]]()
        self._expanded = 0

    # ── pieces ──────────────────────────────────────────────────────────────

    @always_inline
    def pointer(self, piece: Piece) -> Bytes:
        var n = len(self.src)
        if piece.at < n:
            return untracked(self.src.unsafe_ptr()).unsafe_offset(piece.at)
        return untracked(self.extra.unsafe_ptr()).unsafe_offset(piece.at - n)

    def string(self, piece: Piece) -> String:
        if piece.len == 0:
            return String()
        return String(_view(self.pointer(piece), piece.len))

    @always_inline
    def _piece(mut self, start: Int, end: Int) -> Piece:
        """Bytes of the current input, copied only if it is an entity."""
        if len(self._inputs) == 0:
            return Piece(start, end - start)
        var at = len(self.extra)
        append_bytes(self.extra, self._p.unsafe_offset(start), end - start)
        return Piece(len(self.src) + at, end - start)

    def _since(self, at: Int) -> Piece:
        return Piece(len(self.src) + at, len(self.extra) - at)

    # ── errors and small steps ──────────────────────────────────────────────

    def depth(self) -> Int:
        return len(self._stack)

    def _error(self, msg: String) -> Error:
        var pos = self._pos
        var p = self._p
        var context: String
        if len(self._inputs) > 0:
            p = self._inputs[0].p
            pos = self._inputs[0].pos
            context = "in the entity referred to before "
        else:
            context = "at "
        return Error("xml: ", msg, " ", context, place(p, pos))

    @always_inline
    def _at(self, k: Int) -> UInt8:
        """The byte `k` ahead, or 0, which no document contains."""
        var pos = self._pos + k
        return self._p.unsafe_offset(pos)[] if pos < self._n else 0

    def _starts_with(self, lit: StaticString) -> Bool:
        var n = lit.byte_length()
        if self._pos + n > self._n:
            return False
        var l = untracked(lit.unsafe_ptr())
        return _same(self._p.unsafe_offset(self._pos), l, n)

    @always_inline
    def _skip_space(mut self) -> Bool:
        var start = self._pos
        while self._pos < self._n and is_space(
            self._p.unsafe_offset(self._pos)[]
        ):
            self._pos += 1
        return self._pos > start

    def _need_space(mut self, after: StaticString) raises:
        if not self._skip_space():
            raise self._error(String("expected a space after ", after))

    def _need(mut self, lit: StaticString) raises:
        if not self._starts_with(lit):
            raise self._error(String("expected '", lit, "'"))
        self._pos += lit.byte_length()

    @always_inline
    def _name(mut self) raises -> Int:
        """Steps over a name and returns where it began."""
        var start = self._pos
        var pos = start
        while (
            pos < self._n
            and ascii_name_class(self._p.unsafe_offset(pos)[]) != 0
        ):
            pos += 1
        if (
            pos == start or ascii_name_class(self._p.unsafe_offset(start)[]) < 2
        ) or (pos < self._n and self._p.unsafe_offset(pos)[] >= 128):
            return self._any_name(True)
        self._pos = pos
        return start

    def _any_name(mut self, strict_start: Bool) raises -> Int:
        """A name with characters outside ASCII, or (`strict_start` off) an
        `Nmtoken`."""
        var start = self._pos
        while self._pos < self._n:
            var c = self._p.unsafe_offset(self._pos)[]
            var first = strict_start and self._pos == start
            if c < 128:
                if ascii_name_class(c) < UInt8(2 if first else 1):
                    break
                self._pos += 1
                continue
            var got = decode_utf8(self._p, self._pos, self._n)
            if not (is_name_start(got[0]) if first else is_name_char(got[0])):
                break
            self._pos += got[1]
        if self._pos == start:
            raise self._error("expected a name")
        return start

    def _name_string(mut self) raises -> String:
        var start = self._name()
        return String(_view(self._p.unsafe_offset(start), self._pos - start))

    # ── references ──────────────────────────────────────────────────────────

    def _char_reference(mut self) raises -> Int:
        """`&#65;` or `&#x41;`, from the `&`."""
        self._pos += 2
        var hex = self._at(0) == 120
        if hex:
            self._pos += 1
        var cp = 0
        var digits = 0
        while True:
            var c = Int(self._at(0))
            var d = -1
            if c >= 48 and c <= 57:
                d = c - 48
            elif hex and c >= 97 and c <= 102:
                d = c - 87
            elif hex and c >= 65 and c <= 70:
                d = c - 55
            if d < 0:
                break
            cp = min(cp * (16 if hex else 10) + d, 0x110000)
            digits += 1
            self._pos += 1
        if digits == 0 or self._at(0) != 59:
            raise self._error("bad character reference")
        if not is_char(cp):
            raise self._error("character reference to a character XML forbids")
        self._pos += 1
        return cp

    def _entity_name(mut self) raises -> Int:
        """`&name;` from the `&`; returns where the name began. It ends one
        byte before the position this leaves."""
        self._pos += 1
        var start = self._name()
        if self._at(0) != 59:
            raise self._error("expected ';' after an entity name")
        self._pos += 1
        return start

    @always_inline
    def _predefined(self, start: Int) -> Int:
        """The character of `lt`, `gt`, `amp`, `quot` or `apos`, or 0."""
        var n = self._pos - 1 - start
        var p = self._p.unsafe_offset(start)
        var a = p[]
        if n == 2 and p.unsafe_offset(1)[] == 116:
            return 60 if a == 108 else (62 if a == 103 else 0)
        if n == 3 and _view(p, n) == "amp":
            return 38
        if n == 4 and _view(p, n) == "quot":
            return 34
        if n == 4 and _view(p, n) == "apos":
            return 39
        return 0

    def _find_entity(self, name: String) raises -> Int:
        """The entity's index, or -1 if it may be declared where this parser
        doesn't look."""
        var got = self._general.get(name)
        if got:
            return got.value()
        if self._has_external and not self._standalone:
            return -1
        raise self._error(String("undeclared entity &", name, ";"))

    def _spend(mut self, n: Int) raises:
        self._expanded += n
        if (
            self._expanded > _EXPANSION_FLOOR
            and self._expanded > _EXPANSION_FACTOR * len(self.src)
        ):
            raise self._error("entities expand to too much text")

    def _enter(mut self, entity: Int) raises:
        """Goes on reading in an entity's text."""
        if self._entities[entity].open:
            raise self._error("entity refers to itself")
        if len(self._inputs) >= _NESTING:
            raise self._error("entities nested too deeply")
        self._spend(len(self._entities[entity].text))
        self._entities[entity].open = True
        self._inputs.append(
            _Input(self._p, self._n, self._pos, entity, len(self._stack))
        )
        # SAFETY: an entity's text never changes once declared, and moving
        # the list that holds it keeps its storage.
        self._p = untracked(self._entities[entity].text.unsafe_ptr())
        self._n = len(self._entities[entity].text)
        self._pos = 0

    def _leave(mut self) raises:
        if len(self._stack) != self._inputs[len(self._inputs) - 1].depth:
            raise self._error("element begins and ends in different entities")
        var back = self._inputs.pop()
        self._entities[back.entity].open = False
        self._p = back.p
        self._n = back.n
        self._pos = back.pos

    # ── attribute values ────────────────────────────────────────────────────

    def _value(mut self) raises -> Piece:
        """A quoted attribute value, references resolved and white space
        turned into spaces."""
        var q = self._at(0)
        if q != 34 and q != 39:
            raise self._error("expected a quoted value")
        self._pos += 1
        var start = self._pos
        var pos = find_value_end(self._p, start, self._n, q)
        if pos < self._n and self._p.unsafe_offset(pos)[] == q:
            self._pos = pos + 1
            return self._piece(start, pos)
        var at = len(self.extra)
        self._pos = start
        self._expand_value(q, 0)
        if self._pos >= self._n:
            raise self._error("unterminated value")
        self._pos += 1
        return self._since(at)

    def _expand_value(mut self, q: UInt8, nesting: Int) raises:
        """Appends to `extra` up to the quote `q` (0: up to the end)."""
        while self._pos < self._n:
            var c = self._p.unsafe_offset(self._pos)[]
            if c == q:
                return
            if c == 60:
                raise self._error("'<' in an attribute value")
            if c != 38:
                self.extra.append(32 if is_space(c) else c)
                self._pos += 1
                continue
            if self._at(1) == 35:
                append_utf8(self.extra, self._char_reference())
                continue
            var start = self._entity_name()
            var known = self._predefined(start)
            if known:
                self.extra.append(UInt8(known))
                continue
            var name = String(
                _view(self._p.unsafe_offset(start), self._pos - 1 - start)
            )
            var e = self._find_entity(name)
            if e < 0:
                if not self._skipped:
                    self._skipped = name^
                continue
            if self._entities[e].external:
                raise self._error("external entity in an attribute value")
            if nesting >= _NESTING:
                raise self._error("entities nested too deeply")
            self._enter(e)
            self._expand_value(0, nesting + 1)
            self._leave()

    def _collapse(mut self, piece: Piece) -> Piece:
        """The value of an attribute that isn't CDATA: no spaces at the ends,
        single ones inside."""
        var at = len(self.extra)
        var pending = False
        for k in range(piece.len):
            var c = self.pointer(piece).unsafe_offset(k)[]
            if c == 32:
                pending = len(self.extra) > at
                continue
            if pending:
                self.extra.append(32)
                pending = False
            self.extra.append(c)
        return self._since(at)

    def _apply_attdefs(mut self) raises:
        var element = self.string(self.name)
        if element not in self._attdefs:
            return
        var defs = self._attdefs[element].copy()
        var given = len(self.attrs)
        for d in defs:
            var found = False
            for k in range(given):
                if self.string(self.attrs[k].name) == d.name:
                    found = True
                    if d.tokens:
                        self.attrs[k].value = self._collapse(
                            self.attrs[k].value
                        )
                    break
            if not found and d.has_default:
                if d.skipped and not self._skipped:
                    self._skipped = d.skipped
                var at = len(self.extra)
                self.extra.extend(d.name.as_bytes())
                var name = self._since(at)
                at = len(self.extra)
                self.extra.extend(Span(d.default))
                self._spend(len(d.default))
                self.attrs.append(AttrPiece(name, self._since(at)))

    def _check_unique(self) raises:
        var n = len(self.attrs)
        if n <= 12:
            for i in range(1, n):
                var a = self.attrs[i].name
                for j in range(i):
                    var b = self.attrs[j].name
                    if a.len == b.len and _same(
                        self.pointer(a), self.pointer(b), a.len
                    ):
                        raise self._error(
                            String("attribute ", self.string(a), " given twice")
                        )
            return
        var seen = Set[String]()
        for a in self.attrs:
            var name = self.string(a.name)
            if name in seen:
                raise self._error(String("attribute ", name, " given twice"))
            seen.add(name)

    # ── content ─────────────────────────────────────────────────────────────

    def advance(mut self) raises:
        """Moves to the next event."""
        if not self._started:
            self._started = True
            if self._starts_with("<?xml") and is_space(self._at(5)):
                self._declaration()
        if self._owes_start:
            self._owes_start = False
            self.kind = EVENT_START
            self.name = self._owed_name
            return
        if self._owes_end:
            self._owes_end = False
            self.kind = EVENT_END
            return
        while True:
            if self._pos >= self._n:
                if len(self._inputs) > 0:
                    self._leave()
                    continue
                if len(self._stack) > 0:
                    raise self._error(
                        String(
                            "unclosed element <",
                            self.string(self._stack[len(self._stack) - 1]),
                            ">",
                        )
                    )
                if not self._seen_root:
                    raise self._error("document has no root element")
                self.kind = EVENT_EOF
                return
            if self._p.unsafe_offset(self._pos)[] != 60:
                if len(self._stack) == 0:
                    if not self._skip_space():
                        raise self._error("text outside the root element")
                    continue
                if self._text():
                    return
                continue
            var c = self._at(1)
            if c == 47:
                self._end_tag()
                return
            if c == 33:
                if self._starts_with("<!--"):
                    self._comment()
                    continue
                if self._starts_with("<![CDATA["):
                    if len(self._stack) == 0:
                        raise self._error("CDATA outside the root element")
                    self._cdata()
                    return
                if self._starts_with("<!DOCTYPE"):
                    if (
                        self._seen_root
                        or self._seen_doctype
                        or len(self._inputs) > 0
                    ):
                        raise self._error("misplaced DOCTYPE")
                    self._seen_doctype = True
                    self._doctype()
                    continue
                raise self._error("unknown markup")
            if c == 63:
                self._instruction()
                return
            self._start_tag()
            return

    def _start_tag(mut self) raises:
        if len(self._stack) == 0 and self._seen_root:
            raise self._error("more than one root element")
        self._pos += 1
        var start = self._name()
        self.name = self._piece(start, self._pos)
        self.attrs.clear()
        self.kind = EVENT_START
        while True:
            var spaced = self._skip_space()
            var c = self._at(0)
            if c == 62:  # '>'
                self._pos += 1
                self._stack.append(self.name)
                break
            if c == 47:  # '/>'
                if self._at(1) != 62:
                    raise self._error("expected '/>'")
                self._pos += 2
                self._owes_end = True
                break
            if self._pos >= self._n:
                raise self._error(
                    String("unterminated start tag <", self.string(self.name))
                )
            if not spaced:
                raise self._error("expected a space before an attribute")
            start = self._name()
            var name = self._piece(start, self._pos)
            _ = self._skip_space()
            if self._at(0) != 61:
                raise self._error(
                    String("expected '=' after attribute ", self.string(name))
                )
            self._pos += 1
            _ = self._skip_space()
            self.attrs.append(AttrPiece(name, self._value()))
        self._seen_root = True
        if len(self.attrs) > 1:
            self._check_unique()
        if self._attdefs:
            self._apply_attdefs()
        if self._skipped:
            # Say so first; the start tag comes next.
            self._owes_start = True
            self._owed_name = self.name
            var at = len(self.extra)
            self.extra.extend(self._skipped.as_bytes())
            self.name = self._since(at)
            self.kind = EVENT_SKIPPED
            self._skipped = String()

    def _end_tag(mut self) raises:
        var depth = len(self._stack)
        if depth == 0:
            raise self._error("end tag without a start tag")
        if (
            len(self._inputs) > 0
            and self._inputs[len(self._inputs) - 1].depth == depth
        ):
            raise self._error("element begins and ends in different entities")
        self._pos += 2
        var open = self._stack[depth - 1]
        var start = self._pos
        var fits = start + open.len < self._n and _same(
            self.pointer(open), self._p.unsafe_offset(start), open.len
        )
        if fits:
            self._pos += open.len
            var c = self._at(0)
            fits = c == 62 or is_space(c)
        if not fits:
            self._pos = start
            var name = self._name_string()
            self._pos = start - 2
            raise self._error(
                String(
                    "mismatched </",
                    name,
                    ">, expected </",
                    self.string(open),
                    ">",
                )
            )
        _ = self._skip_space()
        if self._at(0) != 62:
            raise self._error("expected '>' to end an end tag")
        self._pos += 1
        _ = self._stack.pop()
        self.name = open
        self.kind = EVENT_END

    def _text(mut self) raises -> Bool:
        """A run of text; False if there turned out to be none, because an
        entity with markup starts here."""
        self.kind = EVENT_TEXT
        var start = self._pos
        var at = len(self.extra)
        var copied = False
        while True:
            self._pos = find_any[60, 38, 93, 60](self._p, self._pos, self._n)
            if self._pos >= self._n:
                break
            var c = self._p.unsafe_offset(self._pos)[]
            if c == 60:
                break
            if c == 93:
                if self._at(1) == 93 and self._at(2) == 62:
                    raise self._error("']]>' in text")
                self._pos += 1
                continue
            var amp = self._pos
            var cp: Int
            var name = 0
            if self._at(1) == 35:
                cp = self._char_reference()
            else:
                name = self._entity_name()
                cp = self._predefined(name)
            if cp == 0:
                # Hand over the text before the entity first.
                if amp > start or copied:
                    if not copied:
                        self.text = self._piece(start, amp)
                    else:
                        append_bytes(
                            self.extra,
                            self._p.unsafe_offset(start),
                            amp - start,
                        )
                        self.text = self._since(at)
                    self._pos = amp
                    return True
                return self._general_entity(name)
            append_bytes(self.extra, self._p.unsafe_offset(start), amp - start)
            append_utf8(self.extra, cp)
            copied = True
            start = self._pos
        if copied:
            append_bytes(
                self.extra, self._p.unsafe_offset(start), self._pos - start
            )
            self.text = self._since(at)
        else:
            self.text = self._piece(start, self._pos)
        return True

    def _general_entity(mut self, start: Int) raises -> Bool:
        var name = String(
            _view(self._p.unsafe_offset(start), self._pos - 1 - start)
        )
        var e = self._find_entity(name)
        if e >= 0 and self._entities[e].unparsed:
            raise self._error("reference to an unparsed entity")
        if e < 0 or self._entities[e].external:
            self.kind = EVENT_SKIPPED
            self.name = self._piece(start, self._pos - 1)
            return True
        self._enter(e)
        return False

    def _cdata(mut self) raises:
        self._pos += 9
        var start = self._pos
        while True:
            self._pos = find_any[93, 93, 93, 93](self._p, self._pos, self._n)
            if self._pos >= self._n:
                raise self._error("unterminated CDATA section")
            if self._at(1) == 93 and self._at(2) == 62:
                break
            self._pos += 1
        self.kind = EVENT_TEXT
        self.text = self._piece(start, self._pos)
        self._pos += 3

    def _comment(mut self) raises:
        self._pos += 4
        while True:
            self._pos = find_any[45, 45, 45, 45](self._p, self._pos, self._n)
            if self._pos >= self._n:
                raise self._error("unterminated comment")
            if self._at(1) == 45:
                if self._at(2) != 62:
                    raise self._error("'--' in a comment")
                self._pos += 3
                return
            self._pos += 1

    def _instruction(mut self) raises:
        self._pos += 2
        var start = self._name()
        if self._pos - start == 3:
            var p = self._p.unsafe_offset(start)
            if (
                p[] | 32 == 120
                and p.unsafe_offset(1)[] | 32 == 109
                and p.unsafe_offset(2)[] | 32 == 108
            ):
                raise self._error("misplaced XML declaration")
        self.name = self._piece(start, self._pos)
        if not self._skip_space() and not self._starts_with("?>"):
            raise self._error("expected '?>'")
        start = self._pos
        while True:
            self._pos = find_any[63, 63, 63, 63](self._p, self._pos, self._n)
            if self._pos >= self._n:
                raise self._error("unterminated processing instruction")
            if self._at(1) == 62:
                break
            self._pos += 1
        self.kind = EVENT_PI
        self.text = self._piece(start, self._pos)
        self._pos += 2

    # ── the prolog ──────────────────────────────────────────────────────────

    def _declaration(mut self) raises:
        """`<?xml version="1.0" encoding="UTF-8" standalone="yes"?>`."""
        self._pos += 5
        self._need_space("<?xml")
        self._need("version")
        var version = self._pseudo_value()
        if (
            not version.startswith("1.")
            or version.byte_length() < 3
            or not _digits(version.as_bytes()[2:])
        ):
            raise self._error(String("unknown XML version ", version))
        var spaced = self._skip_space()
        if spaced and self._starts_with("encoding"):
            self._pos += 8
            var enc = self._pseudo_value()
            if not _is_encoding_name(enc.as_bytes()):
                raise self._error("bad encoding name")
            spaced = self._skip_space()
        if spaced and self._starts_with("standalone"):
            self._pos += 10
            var alone = self._pseudo_value()
            if alone != "yes" and alone != "no":
                raise self._error("standalone must be yes or no")
            self._standalone = alone == "yes"
            _ = self._skip_space()
        self._need("?>")

    def _pseudo_value(mut self) raises -> String:
        _ = self._skip_space()
        self._need("=")
        _ = self._skip_space()
        return self._literal()

    def _literal(mut self) raises -> String:
        """What is between two quotes, as it is."""
        var q = self._at(0)
        if q != 34 and q != 39:
            raise self._error("expected a quoted literal")
        var start = self._pos + 1
        var pos = start
        while pos < self._n and self._p.unsafe_offset(pos)[] != q:
            pos += 1
        if pos >= self._n:
            raise self._error("unterminated literal")
        self._pos = pos + 1
        return String(_view(self._p.unsafe_offset(start), pos - start))

    def _external_id(mut self, notation: Bool = False) raises -> Bool:
        """`SYSTEM "…"` or `PUBLIC "…" "…"`; False if there is neither."""
        if self._starts_with("SYSTEM"):
            self._pos += 6
            self._need_space("SYSTEM")
            _ = self._literal()
            return True
        if not self._starts_with("PUBLIC"):
            return False
        self._pos += 6
        self._need_space("PUBLIC")
        var public = self._literal()
        for c in public.as_bytes():
            if not _is_pubid(c):
                raise self._error(
                    "character not allowed in a public identifier"
                )
        var spaced = self._skip_space()
        var c = self._at(0)
        if c != 34 and c != 39:
            if notation:
                return True
            raise self._error("expected a system identifier")
        if not spaced:
            raise self._error("expected a space before a system identifier")
        _ = self._literal()
        return True

    def _doctype(mut self) raises:
        self._pos += 9
        self._need_space("<!DOCTYPE")
        _ = self._name()
        if self._skip_space() and self._external_id():
            self._has_external = True
            _ = self._skip_space()
        if self._at(0) == 91:  # '['
            self._pos += 1
            self._subset(0)
            _ = self._skip_space()
        self._need(">")

    def _subset(mut self, nesting: Int) raises:
        """The internal subset, up to its `]`, or a parameter entity in it."""
        while True:
            _ = self._skip_space()
            var c = self._at(0)
            if self._pos >= self._n:
                if nesting > 0:
                    return
                raise self._error("unterminated DOCTYPE")
            if c == 93 and nesting == 0:
                self._pos += 1
                return
            if c == 37:  # '%'
                self._parameter_reference(nesting)
            elif self._starts_with("<!--"):
                self._comment()
            elif self._starts_with("<?"):
                self._instruction()
            elif self._starts_with("<!ENTITY"):
                self._pos += 8
                self._need_space("<!ENTITY")
                self._entity_declaration()
            elif self._starts_with("<!ATTLIST"):
                self._pos += 9
                self._need_space("<!ATTLIST")
                self._attlist_declaration()
            elif self._starts_with("<!ELEMENT"):
                self._pos += 9
                self._need_space("<!ELEMENT")
                self._element_declaration()
            elif self._starts_with("<!NOTATION"):
                self._pos += 10
                self._need_space("<!NOTATION")
                _ = self._name()
                self._need_space("a notation's name")
                if not self._external_id(notation=True):
                    raise self._error("expected SYSTEM or PUBLIC")
                self._end_declaration()
            else:
                raise self._error("unknown declaration in the DOCTYPE")

    def _end_declaration(mut self) raises:
        _ = self._skip_space()
        self._need(">")

    def _parameter_reference(mut self, nesting: Int) raises:
        self._pos += 1
        var name = self._name_string()
        self._need(";")
        # Any reference, even one that is read, makes an undeclared entity a
        # question of validity.
        self._has_external = True
        var got = self._parameter.get(name)
        if not got or self._entities[got.value()].external:
            # What it declares is unknown, and so is whether a declaration
            # after it is the first of its name.
            if not self._standalone:
                self._stop_declaring = True
            return
        if nesting >= _NESTING:
            raise self._error("entities nested too deeply")
        self._enter(got.value())
        self._subset(nesting + 1)
        self._leave()

    def _entity_declaration(mut self) raises:
        var parameter = self._at(0) == 37
        if parameter:
            self._pos += 1
            self._need_space("%")
        var name = self._name_string()
        self._need_space("an entity's name")
        var entity = _Entity(List[UInt8](), False, False, False)
        if self._external_id():
            entity.external = True
            var spaced = self._skip_space()
            if self._starts_with("NDATA"):
                if parameter or not spaced:
                    raise self._error("misplaced NDATA")
                self._pos += 5
                self._need_space("NDATA")
                _ = self._name()
                entity.unparsed = True
        else:
            entity.text = self._entity_value()
        self._end_declaration()
        if self._stop_declaring:
            return
        ref names = self._parameter if parameter else self._general
        if name not in names:  # the first declaration counts
            names[name] = len(self._entities)
            self._entities.append(entity^)

    def _entity_value(mut self) raises -> List[UInt8]:
        """Character references are resolved now, entities where the text is
        used."""
        var q = self._at(0)
        if q != 34 and q != 39:
            raise self._error("expected an entity's value")
        self._pos += 1
        var out = List[UInt8]()
        while self._pos < self._n:
            var c = self._p.unsafe_offset(self._pos)[]
            if c == q:
                self._pos += 1
                return out^
            if c == 37:
                raise self._error("'%' in an entity's value")
            if c == 38:
                if self._at(1) == 35:
                    append_utf8(out, self._char_reference())
                    continue
                var start = self._pos
                _ = self._entity_name()
                append_bytes(
                    out, self._p.unsafe_offset(start), self._pos - start
                )
                continue
            out.append(c)
            self._pos += 1
        raise self._error("unterminated entity value")

    def _attlist_declaration(mut self) raises:
        var element = self._name_string()
        var defs = List[_AttDef]()
        while True:
            var spaced = self._skip_space()
            if self._at(0) == 62:
                self._pos += 1
                break
            if not spaced:
                raise self._error("expected a space before an attribute")
            var name = self._name_string()
            self._need_space("an attribute's name")
            var tokens = self._attribute_type()
            self._need_space("an attribute's type")
            var has_default = True
            if self._starts_with("#REQUIRED"):
                self._pos += 9
                has_default = False
            elif self._starts_with("#IMPLIED"):
                self._pos += 8
                has_default = False
            elif self._starts_with("#FIXED"):
                self._pos += 6
                self._need_space("#FIXED")
            var default = List[UInt8]()
            var skipped = String()
            if has_default:
                var value = self._value()
                skipped = self._skipped
                self._skipped = String()
                if tokens:
                    value = self._collapse(value)
                append_bytes(default, self.pointer(value), value.len)
            defs.append(_AttDef(name^, tokens, has_default, default^, skipped^))
        if self._stop_declaring:
            return
        if element not in self._attdefs:
            self._attdefs[element] = List[_AttDef]()
        ref known = self._attdefs[element]
        var names = Set[String]()
        for d in known:
            names.add(d.name)
        for d in defs:
            if d.name not in names:  # the first declaration counts
                names.add(d.name)
                known.append(d.copy())

    def _attribute_type(mut self) raises -> Bool:
        """Steps over the type; False for CDATA."""
        if self._at(0) == 40:  # '('
            self._choices(names=False)
            return True
        var type = self._name_string()
        if type == "CDATA":
            return False
        if type == "NOTATION":
            self._need_space("NOTATION")
            self._choices(names=True)
            return True
        var known = ["ID", "IDREF", "IDREFS", "ENTITY", "ENTITIES", "NMTOKEN"]
        for k in known:
            if type == k:
                return True
        if type != "NMTOKENS":
            raise self._error(String("unknown attribute type ", type))
        return True

    def _choices(mut self, names: Bool) raises:
        self._need("(")
        while True:
            _ = self._skip_space()
            _ = self._any_name(names)
            _ = self._skip_space()
            if self._at(0) == 41:
                self._pos += 1
                return
            self._need("|")

    def _element_declaration(mut self) raises:
        _ = self._name()
        self._need_space("an element's name")
        if self._starts_with("EMPTY"):
            self._pos += 5
        elif self._starts_with("ANY"):
            self._pos += 3
        else:
            self._need("(")
            _ = self._skip_space()
            if self._starts_with("#PCDATA"):
                self._pos += 7
                self._mixed_model()
            else:
                self._children_model()
        self._end_declaration()

    def _mixed_model(mut self) raises:
        var names = False
        while True:
            _ = self._skip_space()
            if self._at(0) == 41:
                self._pos += 1
                break
            self._need("|")
            _ = self._skip_space()
            _ = self._name()
            names = True
        if self._at(0) == 42:
            self._pos += 1
        elif names:
            raise self._error("expected ')*'")

    def _repeat(mut self):
        var c = self._at(0)
        if c == 63 or c == 42 or c == 43:  # '?' '*' '+'
            self._pos += 1

    def _children_model(mut self) raises:
        """After the first `(`: names and groups joined by all `,` or all
        `|`."""
        var joins: List[UInt8] = [0]
        while True:
            _ = self._skip_space()
            if self._at(0) == 40:
                self._pos += 1
                joins.append(0)
                continue
            _ = self._name()
            self._repeat()
            while True:
                _ = self._skip_space()
                var c = self._at(0)
                if c == 41:
                    self._pos += 1
                    self._repeat()
                    _ = joins.pop()
                    if len(joins) == 0:
                        return
                    continue
                var last = len(joins) - 1
                if (c != 44 and c != 124) or (
                    joins[last] != 0 and joins[last] != c
                ):
                    raise self._error("bad content model")
                joins[last] = c
                self._pos += 1
                break


def _digits(b: Span[UInt8, _]) -> Bool:
    for c in b:
        if c < 48 or c > 57:
            return False
    return True


def _is_letter(c: UInt8) -> Bool:
    return (c | 32) >= 97 and (c | 32) <= 122


def _is_encoding_name(b: Span[UInt8, _]) -> Bool:
    if len(b) == 0 or not _is_letter(b[0]):
        return False
    for c in b:
        var digit = c >= 48 and c <= 57
        if not (_is_letter(c) or digit or c == 45 or c == 46 or c == 95):
            return False
    return True


def _is_pubid(c: UInt8) -> Bool:
    if _is_letter(c) or (c >= 48 and c <= 57) or c == 32 or c == 10:
        return True
    for k in "-'()+,./:=?;!*#@$_%".as_bytes():
        if c == k:
            return True
    return False
