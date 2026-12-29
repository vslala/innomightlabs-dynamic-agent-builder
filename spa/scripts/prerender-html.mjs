/** Putting a prerendered page into its HTML file. */

const EMPTY_ROOT = '<div id="root"></div>';

/** The stylesheets a module needs: its own and those of everything it imports, from Vite's build manifest. */
export function stylesheetsFor(manifest, module) {
  const seen = new Set();
  const stylesheets = new Set();
  const visit = (key) => {
    if (seen.has(key)) return;
    seen.add(key);
    const chunk = manifest[key];
    if (!chunk) throw new Error(`${key} is not in the build manifest, so its stylesheets are unknown`);
    chunk.imports?.forEach(visit);
    chunk.css?.forEach((file) => stylesheets.add(`/${file}`));
  };
  visit(module);
  return [...stylesheets];
}

/** `shell` with the page's content in its root element and any stylesheet it lacks linked in its head. */
export function withPageContent(shell, { path, html, stylesheets }) {
  if (!shell.includes(EMPTY_ROOT)) throw new Error(`No empty root element to put ${path} into`);
  const links = stylesheets
    .filter((href) => !shell.includes(`href="${href}"`))
    .map((href) => `  <link rel="stylesheet" crossorigin href="${href}">\n  `)
    .join("");
  // Functions as replacements: a page's text may contain "$&" and the like
  return shell
    .replace("</head>", () => `${links}</head>`)
    .replace(EMPTY_ROOT, () => `<div id="root" data-prerendered="${path}">${html}</div>`);
}
