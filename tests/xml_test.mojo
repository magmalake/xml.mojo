"""Test suite for xml.mojo — pull events, entities, error cases, and the
path queries over an EC2 `DescribeInstances` response."""

from std.testing import TestSuite, assert_equal, assert_raises

from xml import (
    Document,
    EVENT_END,
    EVENT_EOF,
    EVENT_PI,
    EVENT_SKIPPED,
    EVENT_START,
    EVENT_TEXT,
    NO_NODE,
    XmlReader,
    local_name,
)


def _kinds(doc: String) raises -> String:
    """A compact trace: `<a` start, `>a` end, `"t"` text."""
    var r = XmlReader(doc)
    var out = String("")
    while True:
        var ev = r.next()
        if ev.kind == EVENT_EOF:
            return out^
        if ev.kind == EVENT_START:
            out += "<" + ev.name + " "
        elif ev.kind == EVENT_END:
            out += ">" + ev.name + " "
        elif ev.kind == EVENT_TEXT:
            out += '"' + ev.text + '" '


def test_events() raises:
    assert_equal(_kinds("<a>hi<b/>x</a>"), '<a "hi" <b >b "x" >a ')
    assert_equal(
        _kinds('<?xml version="1.0"?>\n<!-- c --><a><![CDATA[<raw>&]]></a>'),
        '<a "<raw>&" >a ',
    )
    assert_equal(_kinds("<!DOCTYPE a [<!ENTITY x 'y'>]><a/>"), "<a >a ")


def test_attributes() raises:
    var r = XmlReader('<a x="1" y=\'two &amp; three\' z = "&#x41;"/>')
    var ev = r.next()
    assert_equal(ev.kind, EVENT_START)
    assert_equal(len(ev.attrs), 3)
    assert_equal(ev.attrs[0].name, "x")
    assert_equal(ev.attrs[1].value, "two & three")
    assert_equal(ev.attrs[2].value, "A")
    assert_equal(r.next().kind, EVENT_END)
    assert_equal(r.next().kind, EVENT_EOF)


def _text(doc: String) raises -> String:
    return Document.parse(doc).text(0)


def _attr(doc: String) raises -> String:
    return Document.parse(doc).attr(0, "x")


def test_references() raises:
    assert_equal(
        _text("<a>&lt;&gt;&amp;&quot;&apos;&#65;&#x1F600;é</a>"), "<>&\"'A😀é"
    )
    for bad in ["&nope;", "a & b", "&#xD800;", "&#0;", "&#;", "&#X41;", "&lt"]:
        with assert_raises():
            _ = _text(String("<a>", bad, "</a>"))
        with assert_raises():
            _ = _text(String("<a x='", bad, "'/>"))


def test_white_space() raises:
    # Line ends become LF; a reference keeps the character it names.
    assert_equal(_text("<a>1\r\n2\r3&#13;</a>"), "1\n2\n3\r")
    assert_equal(_attr("<a x='1\t2\r\n3&#10;'/>"), "1 2 3\n")
    # A value that is a space is a value; indentation isn't.
    assert_equal(_text("<a> </a>"), " ")
    assert_equal(_text("<a>\n  <b/>\n</a>"), "")
    assert_equal(_text("<a>x <b/> <c/>y</a>"), "x  y")


def test_document_type() raises:
    var dtd = String(
        "<!DOCTYPE a [<!-- ]> --><!ENTITY e 'one <b>two</b>'>",
        (
            "<!ENTITY n '&#38;#60;'><!ATTLIST a x NMTOKENS ' p  q ' y ID"
            " #IMPLIED>]>"
        ),
    )
    assert_equal(_kinds(dtd + "<a>&e;</a>"), '<a "one " <b "two" >b >a ')
    assert_equal(_text(dtd + "<a>&n;</a>"), "<")
    assert_equal(_attr(dtd + "<a/>"), "p q")
    assert_equal(_attr(dtd + "<a x=' r '/>"), "r")
    for bad in [
        "<!ELEMENT a (b,c|d)>",
        "<!ATTLIST a x WRONG #IMPLIED>",
        "<!ENTITY e '%p;'>",
        "<!ELEMENT a>",
    ]:
        with assert_raises():
            _ = _kinds(String("<!DOCTYPE a [", bad, "]><a/>"))


def test_entities_outside_the_document() raises:
    var dtd = String("<!DOCTYPE a [<!ENTITY e SYSTEM 'file:///etc/passwd'>]>")
    var r = XmlReader(dtd + "<a>1&e;2</a>")
    var kinds = List[Int]()
    while True:
        var ev = r.next()
        kinds.append(ev.kind)
        if ev.kind == EVENT_SKIPPED:
            assert_equal(ev.name, "e")
        if ev.kind == EVENT_EOF:
            break
    assert_equal(
        kinds,
        [
            EVENT_START,
            EVENT_TEXT,
            EVENT_SKIPPED,
            EVENT_TEXT,
            EVENT_END,
            EVENT_EOF,
        ],
    )
    with assert_raises(contains="&e;"):
        _ = _text(dtd + "<a>&e;</a>")
    with assert_raises(contains="external entity"):
        _ = _text(dtd + "<a x='&e;'/>")


def test_entity_bombs() raises:
    var laughs = String("<!DOCTYPE a [<!ENTITY e0 'ha'>")
    for k in range(1, 12):
        laughs += String("<!ENTITY e", k, " '")
        for _ in range(10):
            laughs += String("&e", k - 1, ";")
        laughs += "'>"
    laughs += "]>"
    with assert_raises(contains="too much text"):
        _ = _text(laughs + "<a>&e11;</a>")
    with assert_raises(contains="too much text"):
        _ = _text(laughs + "<a x='&e11;'/>")
    with assert_raises(contains="itself"):
        _ = _text("<!DOCTYPE a [<!ENTITY e '&f;'><!ENTITY f '&e;'>]><a>&e;</a>")


def test_instructions() raises:
    var r = XmlReader("<?go  now ?><a/>")
    var ev = r.next()
    assert_equal(ev.kind, EVENT_PI)
    assert_equal(ev.name, "go")
    assert_equal(ev.text, "now ")


def test_encodings() raises:
    var utf16: List[UInt8] = [0xFF, 0xFE, 60, 0, 97, 0, 62, 0, 0x2D, 0x4E]
    utf16.extend([UInt8(60), 0, 47, 0, 97, 0, 62, 0])
    assert_equal(Document.parse(data=Span(utf16)).text(0), "中")
    var latin = List[UInt8](
        "<?xml version='1.0' encoding='ISO-8859-1'?><a>".as_bytes()
    )
    latin.append(0xE9)
    latin.extend("</a>".as_bytes())
    assert_equal(Document.parse(data=Span(latin)).text(0), "é")
    # The same byte isn't UTF-8.
    var bad: List[UInt8] = [60, 97, 62, 0xE9, 60, 47, 97, 62]
    with assert_raises(contains="UTF-8"):
        _ = Document.parse(data=Span(bad))


def test_malformed() raises:
    with assert_raises(contains="mismatched"):
        _ = _kinds("<a><b></a></b>")
    with assert_raises(contains="unclosed"):
        _ = _kinds("<a><b></b>")
    with assert_raises(contains="more than one root"):
        _ = _kinds("<a/><b/>")
    with assert_raises(contains="text outside"):
        _ = _kinds("junk<a/>")
    with assert_raises(contains="quoted"):
        _ = _kinds("<a x=1/>")
    with assert_raises(contains="given twice"):
        _ = _kinds("<a x='1' x='2'/>")
    with assert_raises(contains="'<' in"):
        _ = _kinds("<a x='<'/>")
    with assert_raises(contains="']]>'"):
        _ = _kinds("<a>]]></a>")
    with assert_raises(contains="'--'"):
        _ = _kinds("<a><!-- a -- b --></a>")
    with assert_raises(contains="not allowed"):
        _ = _kinds("<a>\x01</a>")
    for bad in [
        "<1a/>",
        "<a x='1'y='2'/>",
        "<a/><!DOCTYPE a>",
        " <?xml version='1.0'?><a/>",
        "<a></a",
        "< a/>",
        "<a>&#1;</a>",
    ]:
        with assert_raises():
            _ = _kinds(String(bad))
    with assert_raises(contains="line 2, column 3"):
        _ = _kinds("<a>\n  </b></a>")
    with assert_raises(contains="no root"):
        _ = Document.parse("  <!-- nothing -->  ")


def test_local_name() raises:
    assert_equal(local_name("ec2:item"), "item")
    assert_equal(local_name("item"), "item")


comptime DESCRIBE_INSTANCES = """<?xml version="1.0" encoding="UTF-8"?>
<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
    <requestId>8f7724cf-496f-496e-8fe3-example</requestId>
    <reservationSet>
        <item>
            <reservationId>r-1234567890abcdef0</reservationId>
            <instancesSet>
                <item>
                    <instanceId>i-1</instanceId>
                    <instanceType>t3.micro</instanceType>
                    <instanceState><code>16</code><name>running</name></instanceState>
                    <tagSet>
                        <item><key>Name</key><value>web &amp; api</value></item>
                    </tagSet>
                </item>
                <item>
                    <instanceId>i-2</instanceId>
                    <instanceType>m7g.large</instanceType>
                    <instanceState><code>80</code><name>stopped</name></instanceState>
                </item>
            </instancesSet>
        </item>
        <item>
            <instancesSet>
                <item>
                    <instanceId>i-3</instanceId>
                    <instanceType>c7i.xlarge</instanceType>
                    <instanceState><code>16</code><name>running</name></instanceState>
                </item>
            </instancesSet>
        </item>
    </reservationSet>
    <nextToken>abc</nextToken>
</DescribeInstancesResponse>"""


def test_document_paths() raises:
    var doc = Document.parse(DESCRIBE_INSTANCES)
    var root = doc.root()
    assert_equal(doc.name(root), "DescribeInstancesResponse")
    assert_equal(
        doc.attr(root, "xmlns"), "http://ec2.amazonaws.com/doc/2016-11-15/"
    )
    assert_equal(doc.child_text(root, "nextToken"), "abc")
    assert_equal(doc.child_text(root, "missing", "dflt"), "dflt")

    var items = doc.find_all(root, "reservationSet/item/instancesSet/item")
    assert_equal(len(items), 3)
    assert_equal(doc.child_text(items[0], "instanceId"), "i-1")
    assert_equal(doc.find_text(items[1], "instanceState/name"), "stopped")
    assert_equal(doc.child_text(items[2], "instanceType"), "c7i.xlarge")
    assert_equal(doc.find_text(items[0], "tagSet/item/value"), "web & api")
    assert_equal(doc.find(items[1], "tagSet/item"), NO_NODE)
    assert_equal(len(doc.find_all(root, "reservationSet/*")), 2)
    # Indentation between elements is not text.
    assert_equal(doc.text(items[0]), "")
    assert_equal(
        doc.parent(items[0]), doc.find(root, "reservationSet/item/instancesSet")
    )


def test_prefixed_names_match_by_local_name() raises:
    var doc = Document.parse('<p:a xmlns:p="u"><p:b>1</p:b><b>2</b></p:a>')
    assert_equal(doc.name(doc.root()), "p:a")
    assert_equal(len(doc.find_all(doc.root(), "b")), 2)


def test_mixed_text_concatenates() raises:
    var doc = Document.parse("<a>x<b/>y<![CDATA[z]]></a>")
    assert_equal(doc.text(doc.root()), "xyz")
    assert_equal(len(doc), 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
