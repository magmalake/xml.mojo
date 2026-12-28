# xml.mojo

[![CI](https://github.com/magmalake/xml.mojo/actions/workflows/ci.yml/badge.svg)](https://github.com/magmalake/xml.mojo/actions/workflows/ci.yml) [![Used by](https://mojourney.dev/badge/magmalake/xml.mojo/used-by.svg)](https://mojourney.dev/repos/magmalake/xml.mojo#used-by) [![Mojo version](https://mojourney.dev/badge/magmalake/xml.mojo/mojo.svg)](https://mojourney.dev/repos/magmalake/xml.mojo)

Part of [**magmalake**](https://magmalake.org) — data lake building blocks in Mojo.

An XML 1.0 parser in pure [Mojo](https://www.modular.com/mojo): no
dependencies, no FFI.

- **`XmlReader`** — a pull parser. `next()` returns start tags (with
  attributes), end tags, text, processing instructions and end of input. A
  self-closing tag produces a start *and* an end. CDATA comes back as text.
- **`Document`** — a read-only tree, stored flat (arrays indexed by node id,
  no recursive structs), answering path queries.

```mojo
from xml import Document

var doc = Document.parse(body)
for item in doc.find_all(doc.root(), "reservationSet/item/instancesSet/item"):
    print(doc.child_text(item, "instanceId"), doc.find_text(item, "instanceState/name"))
var token = doc.child_text(doc.root(), "nextToken")
```

Path segments match the **local** name (`ec2:item` matches `item`), `*` matches
any element, and each segment fans out over every match, so `a/b` is every `b`
under every `a` in document order. An element's `text` is its direct text
content with the whitespace-only runs between child elements dropped.

`Document.parse(text)` and `XmlReader(text)` take a `String`.
`Document.parse(data=bytes)` and `XmlReader(data=bytes)` take the bytes of a file or
a response and work out the encoding: UTF-8, UTF-16, ISO-8859-1 or US-ASCII.

## Install

`xml` is on [Mojo Forge](https://forge.mojolang.org), prebuilt for macOS (Apple silicon) and Linux (x86-64). It needs exactly Mojo 1.3.0:

```sh
pixi init app -c conda-forge -c https://conda.modular.com/max -c https://forge.mojolang.org && cd app
pixi add "mojo-compiler==1.3.0" "https://forge.mojolang.org::xml"
```

Or from a checkout next to your project: `-I ../xml.mojo/src`.

## Correctness

It is a *non-validating processor* of XML 1.0, fifth edition: it checks that a
document is well-formed, not that it follows its DTD.

- **Conformance:** `pixi run conformance` runs the
  [W3C test suite](https://www.w3.org/XML/Test/). All 1,866 cases that apply come out
  right: 932 documents are accepted, with the events expat reports, and 934 are
  rejected. In 59 more, the error is in a file such a parser doesn't read.
- **DTD:** the one inside the document is parsed. Its entities are expanded, its
  attribute defaults filled in and attribute values normalised.
- **Nothing is fetched:** external entities and DTDs are never read. The reader
  reports one as `EVENT_SKIPPED`; `Document` raises an error.
- **Entity bombs** are refused: beyond 8 MiB, entities may expand to at most 100
  times the size of the document.
- **Errors** give the line and column.
- **Not covered:** namespaces are left as written (`local_name` strips a prefix,
  and paths match local names), XML 1.1 documents are read as 1.0, and comments and
  notations are checked but not reported.

## Speed

MB/s on an Apple M4, one thread, against the C and C++ libraries from conda-forge
(`bench/`; expat 2.11.0, libxml2 2.15.4, pugixml 1.15):

| | S3 listing | EC2, indented | OpenStreetMap | English prose | Chinese prose |
|---|---:|---:|---:|---:|---:|
| `XmlReader` | 377 | 402 | 280 | 3142 | 1833 |
| expat | 349 | 322 | 228 | 663 | 1120 |
| `Document` | 705 | 660 | 480 | 6056 | 2705 |
| libxml2 tree | 364 | 280 | 157 | 1828 | 633 |
| pugixml tree | 2760 | 2552 | 2153 | 5066 | 4928 |

pugixml is not a conforming parser: it skips many of the checks above.

## Develop

```bash
pixi run test               # Mojo 1.3.0
pixi run conformance        # the W3C suite; downloads it once
```

## License

Apache-2.0.
