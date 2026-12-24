#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dest="../../Resources/Math"
npm ci --ignore-scripts --no-audit --no-fund
node_modules/.bin/esbuild diagram.ts --bundle --target=safari17 --minify --global-name=JarvisDiagram --outfile="$dest/diagram.js"
cp node_modules/katex/dist/katex.min.js "$dest/"
cp node_modules/katex/LICENSE "$dest/KaTeX-LICENSE.txt"
cp node_modules/pele/LICENSE "$dest/Pele-LICENSE.txt"
cp node_modules/dompurify/LICENSE "$dest/DOMPurify-LICENSE.txt"
