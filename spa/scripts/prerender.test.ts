import { existsSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { PUBLIC_PAGE_MODULES } from "../src/routes/publicPageModules";
import { stylesheetsFor, withPageContent } from "./prerender-html.mjs";

const SHELL = '<head>\n  <link rel="stylesheet" crossorigin href="/assets/index.css">\n  </head><body><div id="root"></div></body>';

describe("public page modules", () => {
  it.each(Object.entries(PUBLIC_PAGE_MODULES))("%s names the file it loads", async (_path, page) => {
    expect(existsSync(new URL(`../${page.file}`, import.meta.url))).toBe(true);
    expect(await page.load()).toBe(await import(/* @vite-ignore */ `../${page.file}`));
  });
});

describe("stylesheetsFor", () => {
  const manifest = {
    "src/pages/Page.tsx": { css: ["assets/page.css"], imports: ["_shared.js"] },
    "_shared.js": { css: ["assets/shared.css"], imports: ["src/pages/Page.tsx"] },
  };

  it("includes the stylesheets of everything the module imports, once each", () => {
    expect(stylesheetsFor(manifest, "src/pages/Page.tsx")).toEqual(["/assets/shared.css", "/assets/page.css"]);
  });

  it("fails for a module the build doesn't list", () => {
    expect(() => stylesheetsFor(manifest, "src/pages/Gone.tsx")).toThrow("not in the build manifest");
  });
});

describe("withPageContent", () => {
  it("fills the root, marks its address and links only the stylesheets the shell lacks", () => {
    const html = withPageContent(SHELL, {
      path: "/pricing",
      html: "<h1>Costs $& up</h1>",
      stylesheets: ["/assets/index.css", "/assets/page.css"],
    });

    expect(html).toContain('<div id="root" data-prerendered="/pricing"><h1>Costs $& up</h1></div>');
    expect(html.match(/assets\/index\.css/g)).toHaveLength(1);
    expect(html.indexOf("assets/page.css")).toBeLessThan(html.indexOf("</head>"));
  });

  it("fails when the shell has no empty root", () => {
    expect(() => withPageContent("<body></body>", { path: "/", html: "", stylesheets: [] })).toThrow("No empty root");
  });
});
