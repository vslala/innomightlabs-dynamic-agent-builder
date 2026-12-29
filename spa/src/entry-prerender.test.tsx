import { describe, expect, it } from "vitest";

import { renderPublicPages } from "./entry-prerender";
import { indexablePaths } from "./routes/publicPages";

/** Its whole content comes from the API, so only the header and footer are prerendered so far. */
const API_FED = "/downloads/plugins/wordpress-ai-search";

describe("prerendered public pages", () => {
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
