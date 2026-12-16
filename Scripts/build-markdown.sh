#!/bin/sh
# Bundle the Markdown and syntax libraries into Resources/markdown.js. Only
# needed after changing a version or a language. Needs npm.
set -eu
cd "$(dirname "$0")/markdown"
npm install --no-audit --no-fund
npx esbuild index.js --bundle --minify --legal-comments=none --target=safari17 --charset=utf8 \
  --banner:js="/* marked 18.4.1 (MIT) and highlight.js 11.11.1 (BSD-3-Clause), built by Scripts/build-markdown.sh. Licences: App/Licenses */" \
  --outfile=../../Sources/whir/Resources/markdown.js
