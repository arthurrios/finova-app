// Builds dist/index.html: page.html with clean-core.mjs put inside it.
// The Artifact frame runs only inline scripts and scripts from a few CDNs, so the core is inlined.
// Usage: node tools/pdf-cleaner/build.mjs
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const core = readFileSync(join(here, "clean-core.mjs"), "utf8").replace(/^export /gm, "");
const page = readFileSync(join(here, "page.html"), "utf8");
if (!page.includes("/*CORE*/")) throw new Error("page.html has no /*CORE*/ marker");
mkdirSync(join(here, "dist"), { recursive: true });
writeFileSync(join(here, "dist", "index.html"), page.replace("/*CORE*/", () => core));
console.log("wrote", join(here, "dist", "index.html"));
