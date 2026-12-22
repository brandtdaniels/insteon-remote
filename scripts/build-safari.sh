#!/usr/bin/env bash
# Builds safari/web's WebAssembly, then loads it in Node to show that it starts and exports what
# the page imports. Needs clang, an llvm-ar, Node and wasm-bindgen of the version in Cargo.toml.
set -euo pipefail
cd "$(dirname "$0")/../safari"

export CC_wasm32_unknown_unknown="${CC_wasm32_unknown_unknown:-clang}"
if [ -z "${AR_wasm32_unknown_unknown:-}" ]; then
  # Linux names it with its version, such as llvm-ar-18, unless the plain name is installed too.
  AR_wasm32_unknown_unknown="$(command -v llvm-ar || find /usr/bin -name 'llvm-ar-*' | sort -V | tail -n 1)"
  [ -n "$AR_wasm32_unknown_unknown" ] || { echo "no llvm-ar: set AR_wasm32_unknown_unknown" >&2; exit 1; }
fi
export AR_wasm32_unknown_unknown

cargo build --release --locked --target wasm32-unknown-unknown
wasm-bindgen --target web --no-typescript --out-dir web \
  target/wasm32-unknown-unknown/release/iroh_safari_test.wasm

node --input-type=module - <<'EOF'
import { copyFileSync, mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
// A .mjs copy, so Node reads it as the module a browser does.
const copy = join(mkdtempSync(join(tmpdir(), "safari-")), "page.mjs");
copyFileSync("web/iroh_safari_test.js", copy);
const page = await import(pathToFileURL(copy).href);
page.initSync({ module: readFileSync("web/iroh_safari_test_bg.wasm") });
for (const file of ["web/index.html", "web/control.html"]) {
  const names = readFileSync(file, "utf8").match(/import init, \{([^}]*)\} from "\.\/iroh_safari_test\.js"/)[1].split(",").map((n) => n.trim());
  const missing = names.filter((name) => typeof page[name] !== "function");
  if (missing.length) throw new Error(`${file} imports what the module lacks: ${missing.join(", ")}`);
  console.log(`The module loads and exports ${names.join(" and ")}, which ${file} imports.`);
}
process.exit(0);
EOF
