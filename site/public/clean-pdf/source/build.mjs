// Builds dist/: index.html (page.html with both cores put inside it), the MuPDF WebAssembly file,
// and the source files the page shows (the AGPL requires offering them).
// The Artifact frame runs only inline scripts and scripts from a few CDNs, so the cores are
// inlined; the .wasm is fetched from the artifact itself.
// Usage: node tools/pdf-cleaner/build.mjs <folder with node_modules/mupdf@1.28.6>
import { readFileSync, writeFileSync, mkdirSync, copyFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const modules = resolve(process.argv[2] ?? ".", "node_modules");
const strip = (src) => src.replace(/^import .*$/gm, "").replace(/^export /gm, "");
const core = strip(readFileSync(join(here, "words.mjs"), "utf8"))
  + "\n" + strip(readFileSync(join(here, "clean-core.mjs"), "utf8"))
  + "\n" + strip(readFileSync(join(here, "redact-core.mjs"), "utf8"));
const page = readFileSync(join(here, "page.html"), "utf8");
if (!page.includes("/*CORE*/")) throw new Error("page.html has no /*CORE*/ marker");

const dist = join(here, "dist");
mkdirSync(join(dist, "source"), { recursive: true });
// Integrity fingerprints from the exact package files. jsDelivr serves npm files unchanged (checked
// byte for byte on 2026-12-02), so these match what the browser downloads.
const sri = (rel) => "sha384-" + createHash("sha384").update(readFileSync(join(modules, rel))).digest("base64");
const JSD = "https://cdn.jsdelivr.net/npm/";
const importmap = { imports: {}, integrity: {
  [JSD + "pdfjs-dist@4.10.38/build/pdf.min.mjs"]: sri("pdfjs-dist/build/pdf.min.mjs"),
  [JSD + "pdfjs-dist@4.10.38/build/pdf.worker.min.mjs"]: sri("pdfjs-dist/build/pdf.worker.min.mjs"),
  [JSD + "mupdf@1.28.6/dist/mupdf.js"]: sri("mupdf/dist/mupdf.js"),
  [JSD + "mupdf@1.28.6/dist/mupdf-wasm.js"]: sri("mupdf/dist/mupdf-wasm.js"),
} };
const wasmSha = createHash("sha256").update(readFileSync(join(modules, "mupdf/dist/mupdf-wasm.wasm"))).digest("hex");
for (const [pkg, version] of [["pdfjs-dist", "4.10.38"], ["mupdf", "1.28.6"], ["pdf-lib", "1.17.1"]]) {
  const got = JSON.parse(readFileSync(join(modules, pkg, "package.json"), "utf8")).version;
  if (got !== version) throw new Error(`${pkg} is ${got}, the page pins ${version}`);
}
let html = page.replace("/*CORE*/", () => core)
  .replace("__IMPORTMAP__", JSON.stringify(importmap))
  .replace("__SRI_PDFLIB__", sri("pdf-lib/dist/pdf-lib.min.js"))
  .replace("__WASM_SHA256__", wasmSha);
if (/__[A-Z0-9_]+__/.test(html)) throw new Error("a placeholder was not filled");
writeFileSync(join(dist, "index.html"), html);
copyFileSync(join(modules, "mupdf/dist/mupdf-wasm.wasm"), join(dist, "mupdf-wasm.wasm"));
for (const f of ["page.html", "words.mjs", "clean-core.mjs", "redact-core.mjs", "build.mjs"]) copyFileSync(join(here, f), join(dist, "source", f));
copyFileSync(join(here, "LICENSE.txt"), join(dist, "source", "LICENSE.txt"));
console.log("wrote", dist);

// --site: also copy the page into Finova's website (site/public/clean-pdf; the old /limpar-pdf link redirects there), where saving works as
// a normal download. The .wasm is ignored by git there (10 MB); this copy puts it in place before
// `firebase deploy --only hosting` from site/.
if (process.argv.includes("--site")) {
  const site = join(here, "..", "..", "site", "public", "clean-pdf");
  mkdirSync(join(site, "source"), { recursive: true });
  // Claude's viewer wraps the page in its own document; a website needs the wrapper itself,
  // above all the viewport tag, or phones render it at desktop width.
  const wrapped = '<!doctype html><html lang="pt-BR"><head><meta charset="utf-8">'
    + '<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">'
    + '<meta name="robots" content="noindex">'
    // Relative paths (mupdf-wasm.wasm, source/...) must resolve inside /clean-pdf/ even when
    // the page is opened as /clean-pdf with no trailing slash.
    + '<base href="/clean-pdf/"></head><body>' + html + "</body></html>";
  writeFileSync(join(site, "index.html"), wrapped);
  copyFileSync(join(dist, "mupdf-wasm.wasm"), join(site, "mupdf-wasm.wasm"));
  for (const f of ["page.html", "words.mjs", "clean-core.mjs", "redact-core.mjs", "build.mjs", "LICENSE.txt"]) {
    copyFileSync(join(dist, "source", f), join(site, "source", f));
  }
  console.log("copied to", site);
}
