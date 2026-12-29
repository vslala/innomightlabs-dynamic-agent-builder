/**
 * Run after `vite build`: renders every indexable public page to HTML and writes it into that page's file in dist/,
 * so crawlers get the content without running JavaScript. See docs/LLD-public-page-prerendering.md.
 */
import { readFile, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "vite";

import { stylesheetsFor, withPageContent } from "./prerender-html.mjs";

const root = fileURLToPath(new URL("..", import.meta.url));
const dist = path.join(root, "dist");
const serverDir = path.join(root, "dist-prerender");

process.env.NODE_ENV = "production";
await build({ root, logLevel: "warn", build: { ssr: "src/entry-prerender.tsx", outDir: serverDir } });
const { renderPublicPages } = await import(pathToFileURL(path.join(serverDir, "entry-prerender.js")).href);

const manifestDir = path.join(dist, ".vite");
const manifest = JSON.parse(await readFile(path.join(manifestDir, "manifest.json"), "utf8"));
const pages = await renderPublicPages();
for (const page of pages) {
  const file = path.join(dist, page.path === "/" ? "index.html" : `${page.path}.html`);
  const content = { ...page, stylesheets: stylesheetsFor(manifest, page.module) };
  await writeFile(file, withPageContent(await readFile(file, "utf8"), content));
}
// Only this step reads them; neither is part of the site
await rm(serverDir, { recursive: true, force: true });
await rm(manifestDir, { recursive: true, force: true });
console.log(`prerendered ${pages.length} public pages`);
