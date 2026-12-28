"""`xml` — an XML 1.0 parser in pure Mojo.

`xml.reader.XmlReader` is a pull parser (start, end and text events).
`xml.document.Document` is a flat read-only tree that answers path queries,
which is what reading an API response actually needs. Both check that the
document is well-formed; neither validates it or reads anything outside it.
"""

from .scanner import (
    EVENT_END,
    EVENT_EOF,
    EVENT_PI,
    EVENT_SKIPPED,
    EVENT_START,
    EVENT_TEXT,
)
from .reader import Attr, XmlEvent, XmlReader, is_blank, local_name
from .document import Document, NO_NODE
