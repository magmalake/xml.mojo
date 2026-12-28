"""`xml.chars` — the character classes of XML 1.0 and the input clean-up.

`prepare` runs once over a document before parsing: it checks that the bytes
are UTF-8 and that every character is one XML allows, and turns CR and CR LF
into LF. The parser after it can work on bytes without checking again.
"""

from std.bit import count_trailing_zeros
from std.memory import pack_bits

comptime Bytes = ImmPointer[UInt8, ImmUnsafeUntrackedOrigin]

comptime _WIDTH = 16


@always_inline
def untracked(p: ImmPointer[UInt8, _]) -> Bytes:
    """`p` with a lifetime the caller answers for."""
    return p.unsafe_origin_cast[ImmUnsafeUntrackedOrigin]()


@always_inline
def is_space(c: UInt8) -> Bool:
    return c == 32 or c == 10 or c == 9 or c == 13


def _name_table() -> Array[UInt8, 256]:
    """Bit 0: may be in a name. Bit 1: may start one. ASCII only."""
    var t = Array[UInt8, 256](fill=0)
    for c in range(128):
        var letter = (c >= 97 and c <= 122) or (c >= 65 and c <= 90)
        if letter or c == 95 or c == 58:  # '_' ':'
            t[c] = 3
        elif (c >= 48 and c <= 57) or c == 45 or c == 46:  # '-' '.'
            t[c] = 1
    return t^


comptime _NAME = _name_table()


@always_inline
def ascii_name_class(c: UInt8) -> UInt8:
    ref table = materialize[_NAME]()
    return table[Int(c)]


def is_name_start(cp: Int) -> Bool:
    """`NameStartChar`, for a character outside ASCII."""
    return (
        (cp >= 0xC0 and cp <= 0x2FF and cp != 0xD7 and cp != 0xF7)
        or (cp >= 0x370 and cp <= 0x1FFF and cp != 0x37E)
        or cp == 0x200C
        or cp == 0x200D
        or (cp >= 0x2070 and cp <= 0x218F)
        or (cp >= 0x2C00 and cp <= 0x2FEF)
        or (cp >= 0x3001 and cp <= 0xD7FF)
        or (cp >= 0xF900 and cp <= 0xFDCF)
        or (cp >= 0xFDF0 and cp <= 0xFFFD)
        or (cp >= 0x10000 and cp <= 0xEFFFF)
    )


def is_name_char(cp: Int) -> Bool:
    """`NameChar`, for a character outside ASCII."""
    return (
        is_name_start(cp)
        or cp == 0xB7
        or (cp >= 0x300 and cp <= 0x36F)
        or cp == 0x203F
        or cp == 0x2040
    )


def is_char(cp: Int) -> Bool:
    """`Char`: what may appear in a document at all."""
    return (
        (cp >= 0x20 and cp <= 0xD7FF)
        or cp == 9
        or cp == 10
        or cp == 13
        or (cp >= 0xE000 and cp <= 0xFFFD)
        or (cp >= 0x10000 and cp <= 0x10FFFF)
    )


def decode_utf8(p: Bytes, pos: Int, n: Int) -> Tuple[Int, Int]:
    """The code point at `pos` and its length in bytes; length 0 if the bytes
    are not UTF-8."""
    var a = Int(p.unsafe_offset(pos)[])
    if a < 0x80:
        return (a, 1)
    var size = 2 if a < 0xE0 else (3 if a < 0xF0 else 4)
    if a < 0xC2 or a > 0xF4 or pos + size > n:
        return (0, 0)
    var cp = a & (0x7F >> size)
    for k in range(1, size):
        var b = Int(p.unsafe_offset(pos + k)[])
        if b & 0xC0 != 0x80:
            return (0, 0)
        cp = (cp << 6) | (b & 0x3F)
    if size == 3 and (cp < 0x800 or (cp >= 0xD800 and cp <= 0xDFFF)):
        return (0, 0)
    if size == 4 and (cp < 0x10000 or cp > 0x10FFFF):
        return (0, 0)
    return (cp, size)


def append_utf8(mut out: List[UInt8], cp: Int):
    if cp < 0x80:
        out.append(UInt8(cp))
    elif cp < 0x800:
        out.append(UInt8(0xC0 | (cp >> 6)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    elif cp < 0x10000:
        out.append(UInt8(0xE0 | (cp >> 12)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    else:
        out.append(UInt8(0xF0 | (cp >> 18)))
        out.append(UInt8(0x80 | ((cp >> 12) & 0x3F)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))


@always_inline
def append_bytes(mut out: List[UInt8], p: Bytes, n: Int):
    if n > 0:
        out.extend(Span(unsafe_ptr=p, length=n))


@always_inline
def find_any[
    a: UInt8, b: UInt8, c: UInt8, d: UInt8
](p: Bytes, start: Int, n: Int) -> Int:
    """The first of four bytes at or after `start`, or `n`."""
    var pos = start
    while pos + _WIDTH <= n:
        var v = p.unsafe_offset(pos).unsafe_load[_WIDTH]()
        var hit = v.eq(a) | v.eq(b) | v.eq(c) | v.eq(d)
        if hit.reduce_or():
            return pos + Int(count_trailing_zeros(pack_bits(hit)))
        pos += _WIDTH
    while pos < n:
        var x = p.unsafe_offset(pos)[]
        if x == a or x == b or x == c or x == d:
            return pos
        pos += 1
    return n


@always_inline
def find_value_end(p: Bytes, start: Int, n: Int, q: UInt8) -> Int:
    """The first quote `q`, or byte that needs work in an attribute value
    (`&`, `<`, white space but the space), at or after `start`, or `n`."""
    var pos = start
    while pos + _WIDTH <= n:
        var v = p.unsafe_offset(pos).unsafe_load[_WIDTH]()
        var hit = v.eq(q) | v.eq(38) | v.eq(60) | v.lt(32)
        if hit.reduce_or():
            return pos + Int(count_trailing_zeros(pack_bits(hit)))
        pos += _WIDTH
    while pos < n:
        var x = p.unsafe_offset(pos)[]
        if x == q or x == 38 or x == 60 or x < 32:
            return pos
        pos += 1
    return n


@always_inline
def _find_unusual(p: Bytes, start: Int, n: Int) -> Int:
    """The first byte that is not printable ASCII, tab or LF, or `n`."""
    var pos = start
    while pos + _WIDTH <= n:
        var v = p.unsafe_offset(pos).unsafe_load[_WIDTH]()
        var hit = v.ge(128) | (v.lt(32) & v.ne(10) & v.ne(9))
        if hit.reduce_or():
            return pos + Int(count_trailing_zeros(pack_bits(hit)))
        pos += _WIDTH
    while pos < n:
        var x = p.unsafe_offset(pos)[]
        if x >= 128 or (x < 32 and x != 10 and x != 9):
            return pos
        pos += 1
    return n


def place(p: Bytes, pos: Int) -> String:
    """`line 3, column 7`, both from 1, the column in bytes."""
    var line = 1
    var begin = 0
    for k in range(pos):
        if p.unsafe_offset(k)[] == 10:
            line += 1
            begin = k + 1
    return String("line ", line, ", column ", pos - begin + 1)


def prepare(src: Span[UInt8, _]) raises -> List[UInt8]:
    """`src` checked, with line ends as LF and no byte order mark."""
    var n = len(src)
    var p = untracked(src.unsafe_ptr())
    var out = List[UInt8](capacity=n)
    var pos = 0
    if (
        n >= 3
        and p[] == 0xEF
        and p.unsafe_offset(1)[] == 0xBB
        and p.unsafe_offset(2)[] == 0xBF
    ):
        pos = 3
    var done = pos
    while True:
        pos = _find_unusual(p, pos, n)
        if pos >= n:
            break
        var c = p.unsafe_offset(pos)[]
        if c == 13:
            append_bytes(out, p.unsafe_offset(done), pos - done)
            out.append(10)
            pos += 1
            if pos < n and p.unsafe_offset(pos)[] == 10:
                pos += 1
            done = pos
            continue
        # A run of text in another script stays in this loop.
        while pos < n and p.unsafe_offset(pos)[] >= 128:
            var a = p.unsafe_offset(pos)[]
            if a > 0xE0 and a < 0xED and pos + 2 < n:
                # Most of the three-byte characters: no special cases.
                var b = p.unsafe_offset(pos + 1)[]
                var d = p.unsafe_offset(pos + 2)[]
                if (b & 0xC0) == 0x80 and (d & 0xC0) == 0x80:
                    pos += 3
                    continue
            var got = decode_utf8(p, pos, n)
            if got[1] == 0:
                raise Error("xml: not UTF-8 at ", place(p, pos))
            if got[0] == 0xFFFE or got[0] == 0xFFFF:
                raise Error("xml: character not allowed at ", place(p, pos))
            pos += got[1]
        if pos < n:
            c = p.unsafe_offset(pos)[]
            if c < 32 and c != 9 and c != 10 and c != 13:
                raise Error("xml: character not allowed at ", place(p, pos))
    append_bytes(out, p.unsafe_offset(done), n - done)
    _ = src
    return out^


def _utf16(src: Span[UInt8, _], big: Bool) raises -> List[UInt8]:
    if len(src) % 2 != 0:
        raise Error("xml: UTF-16 document has an odd number of bytes")
    var out = List[UInt8](capacity=len(src))
    var k = 0
    while k < len(src):
        var u = _unit(src, k, big)
        k += 2
        if u >= 0xD800 and u <= 0xDFFF:
            var low = _unit(src, k, big) if k < len(src) else 0
            if u >= 0xDC00 or low < 0xDC00 or low > 0xDFFF:
                raise Error("xml: unpaired UTF-16 surrogate")
            u = 0x10000 + ((u - 0xD800) << 10) + (low - 0xDC00)
            k += 2
        append_utf8(out, u)
    return out^


def _unit(src: Span[UInt8, _], k: Int, big: Bool) -> Int:
    var a = Int(src[k])
    var b = Int(src[k + 1])
    return (a << 8) | b if big else (b << 8) | a


def _declared_encoding(src: Span[UInt8, _]) -> String:
    """The `encoding` of an XML declaration in ASCII bytes, lower case; empty
    without one. The parser checks the declaration's syntax later."""
    var head = String()
    if len(src) < 6 or src[0] != 60 or src[1] != 63:  # '<?'
        return head^
    for k in range(min(len(src), 256)):
        if src[k] == 62 or src[k] >= 128:  # '>'
            break
        head += chr(Int(src[k]))
    var h = head.as_bytes()
    if not head.startswith("<?xml") or len(h) < 6 or not is_space(h[5]):
        return String()
    guard case .some(at) = head.find("encoding") else:
        return String()
    var b = head.as_bytes()
    var k = at + 8
    while k < len(b) and (is_space(b[k]) or b[k] == 61):
        k += 1
    if k >= len(b) or (b[k] != 34 and b[k] != 39):
        return String()
    var q = b[k]
    var name = String()
    k += 1
    while k < len(b) and b[k] != q:
        name += chr(Int(b[k]))
        k += 1
    return name.lower()


def to_utf8(src: Span[UInt8, _]) raises -> List[UInt8]:
    """Decodes a document's bytes: UTF-8, UTF-16, ISO-8859-1 or US-ASCII, told
    by the byte order mark or the XML declaration."""
    var n = len(src)
    if n >= 2:
        var a = src[0]
        var b = src[1]
        var mark = (a == 0xFE and b == 0xFF) or (a == 0xFF and b == 0xFE)
        if mark or (a == 0 and b == 60) or (a == 60 and b == 0):
            var out = _utf16(src[2:] if mark else src, a == 0xFE or a == 0)
            var said = _declared_encoding(Span(out))
            if said and not said.startswith("utf-16"):
                raise Error("xml: UTF-16 document declares encoding ", said)
            return out^
    var mark = n >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF
    var enc = _declared_encoding(src[3:] if mark else src)
    if mark and enc and enc != "utf-8" and enc != "utf8":
        raise Error("xml: UTF-8 byte order mark, but declared encoding ", enc)
    if enc == "iso-8859-1" or enc == "latin1":
        var out = List[UInt8](capacity=n + n // 8)
        for k in range(n):
            append_utf8(out, Int(src[k]))
        return out^
    if enc == "us-ascii" or enc == "ascii":
        for k in range(n):
            if src[k] >= 128:
                raise Error("xml: byte ", k, " is not US-ASCII")
    elif enc and enc != "utf-8" and enc != "utf8":
        raise Error("xml: unsupported encoding ", enc)
    return List[UInt8](src)
