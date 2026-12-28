#!/bin/sh
# The W3C XML conformance test suite, fetched once into build/.
set -eu
cd "$(dirname "$0")/.."
SHA=9b61db9f5dbffa545f4b8d78422167083a8568c59bd1129f94138f936cf6fc1f
mkdir -p build
if [ ! -d build/xmlconf ]; then
    curl -fsSL -o build/xmlts.tar.gz https://www.w3.org/XML/Test/xmlts20130923.tar.gz
    python3 -c "import hashlib, sys; sys.exit(hashlib.sha256(open('build/xmlts.tar.gz', 'rb').read()).hexdigest() != '$SHA')" \
        || { echo "xmlts.tar.gz is not the file expected" >&2; exit 1; }
    tar xzf build/xmlts.tar.gz -C build
fi
mojo build -I src tools/xmlconf_dump.mojo -o build/xmlconf_dump
python3 tools/xmlconf.py build/xmlconf build/xmlconf_dump -v
