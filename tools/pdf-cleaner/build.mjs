// Builds dist/: index.html (page.html with both cores put inside it), the MuPDF WebAssembly file,
// and the source files the page shows (the AGPL requires offering them).
// The Artifact frame runs only inline scripts and scripts from a few CDNs, so the cores are
// inlined; the .wasm is fetched from the artifact itself.
// Usage: node tools/pdf-cleaner/build.mjs <folder with node_modules/mupdf@1.28.6>
import { readFileSync, writeFileSync, mkdirSync, copyFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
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
writeFileSync(join(dist, "index.html"), page.replace("/*CORE*/", () => core));
copyFileSync(join(modules, "mupdf/dist/mupdf-wasm.wasm"), join(dist, "mupdf-wasm.wasm"));
for (const f of ["page.html", "words.mjs", "clean-core.mjs", "redact-core.mjs", "build.mjs"]) copyFileSync(join(here, f), join(dist, "source", f));
copyFileSync(join(here, "LICENSE.txt"), join(dist, "source", "LICENSE.txt"));
console.log("wrote", dist);
