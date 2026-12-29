import { afterEach, describe, expect, it, vi } from "vitest";

import { renderPublicPages } from "./entry-prerender";
import { indexablePaths } from "./routes/publicPages";

/** Its whole content comes from the API, so only the header and footer are prerendered so far. */
const API_FED = "/downloads/plugins/wordpress-ai-search";

/**
 * The fields and submit buttons a visitor could use in a form before any script has run: a browser would then submit
 * the form itself. Those in a closed dialog or an inert subtree can't be used.
 */
function usableFormControls(html: string): string[] {
  const open: { tag: string; inForm: boolean; blocked: boolean }[] = [];
  const usable: string[] = [];
  for (const [element, closing, tag, attributes] of html.matchAll(/<(\/?)([a-z][a-z0-9-]*)([^>]*)>/gi)) {
    if (closing) {
      while (open.length && open.pop()!.tag !== tag);
      continue;
    }
    const parent = open.at(-1);
    const node = {
      tag,
      inForm: tag === "form" || !!parent?.inForm,
      blocked: tag === "dialog" || / inert=""/.test(attributes) || !!parent?.blocked,
    };
    if (node.inForm && !node.blocked && (tag === "input" || attributes.includes('type="submit"'))) usable.push(element);
    if (!/^(input|img|br|hr|meta|link|source)$/.test(tag)) open.push(node);
  }
  return usable;
}

describe("prerendered public pages", () => {
  afterEach(() => void vi.unstubAllEnvs());

  it("draws the same HTML in any time zone", async () => {
    // A visitor's browser must arrive at the HTML the build made, or React throws it away
    const drawIn = async (zone: string) => {
      vi.stubEnv("TZ", zone);
      vi.resetModules();
      const fresh = await import("./entry-prerender");
      return Object.fromEntries((await fresh.renderPublicPages()).map((page) => [page.path, page.html]));
    };

    expect(await drawIn("America/Los_Angeles")).toEqual(await drawIn("UTC"));
  }, 30_000);

  it("lets no form be used before the app runs", async () => {
    for (const page of await renderPublicPages()) {
      expect(usableFormControls(page.html), page.path).toEqual([]);
    }
  }, 30_000);

  it("draws every indexable page in full, as a signed-out visitor sees it", async () => {
    const pages = await renderPublicPages();

    expect(pages.map((page) => page.path)).toEqual(indexablePaths());
    for (const page of pages) {
      if (page.path !== API_FED) expect(page.html, page.path).toContain("<h1");
      // No script runs for a crawler: nothing may be left loading, or waiting to be swapped in.
      expect(page.html, page.path).not.toMatch(/<!--\$[?!]-->|<script(?![^>]*ld\+json)/);
      expect(page.html, page.path).toContain('href="/features/agents"');
      expect(page.html, page.path).not.toContain('href="/dashboard"');
    }
  }, 30_000);
});
