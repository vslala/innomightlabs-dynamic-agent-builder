import { describe, expect, it } from "vitest";

import {
  buildRobotsTxt,
  buildSitemap,
  indexablePages,
  indexablePaths,
  pageJsonLd,
  pageMeta,
  PUBLIC_PAGES,
  headFor,
  SITE_ORIGIN,
} from "./publicPages";

describe("headFor", () => {
  it("gives a public page its own head, with or without a trailing slash", () => {
    for (const address of ["/docs/faq", "/docs/faq/"]) {
      expect(headFor(address)).toMatchObject({ title: "FAQ | InnoMight Labs", canonical: `${SITE_ORIGIN}/docs/faq` });
    }
  });

  it("gives any other route the home page's words and no canonical address", () => {
    for (const address of ["/dashboard/agents", "/login", "/downloads/plugins/unknown"]) {
      expect(headFor(address)).toEqual({ ...headFor("/"), canonical: null });
    }
  });
});

describe("public pages", () => {
  it("lists only indexable pages with a fixed path", () => {
    const paths = indexablePaths([
      { path: "/", indexed: true },
      { path: "/login", indexed: false },
      { path: "/downloads/plugins/:pluginId", indexed: true },
      { path: "/docs/faq", indexed: true },
    ]);

    expect(paths).toEqual(["/", "/docs/faq"]);
  });

  it("keeps the dashboard and sign-in flow out of the sitemap", () => {
    const paths = indexablePaths();

    expect(paths).toContain("/whats-new");
    expect(paths).not.toContain("/login");
    expect(paths).not.toContain("/invitations/accept");
    expect(PUBLIC_PAGES).toContainEqual({ path: "/invitations/accept", indexed: false });
    expect(buildRobotsTxt()).toContain("Disallow: /invitations/");
    expect(paths.some((path) => path.startsWith("/dashboard"))).toBe(false);
  });

  it("gives every listed page a title and section for /sitemap", () => {
    for (const page of indexablePages()) {
      expect(page.title, page.path).toBeTruthy();
      expect(page.section, page.path).toBeTruthy();
    }
  });

  it("indexes the discovery session with its own canonical URL", () => {
    expect(headFor("/book-demo")).toMatchObject({ title: "Free AI Discovery Session | InnoMight Labs", canonical: `${SITE_ORIGIN}/book-demo` });
    expect(buildSitemap(indexablePaths())).toContain(`<loc>${SITE_ORIGIN}/book-demo</loc>`);
  });

  it("publishes the WordPress AI Search reviewer URL as an indexed static page", () => {
    const path = "/downloads/plugins/wordpress-ai-search";
    expect(indexablePages()).toContainEqual(expect.objectContaining({
      path, indexed: true, title: "Innomight AI Search for WordPress", section: "Product",
    }));
    expect(buildSitemap(indexablePaths())).toContain(
      `<loc>https://innomightlabs.com${path}</loc>`,
    );
    expect(indexablePaths()).not.toContain("/downloads/plugins/:pluginId");
  });

  it("gives every indexed page a title of its own", () => {
    const titles = indexablePages().map((page) => pageMeta(page).title);
    expect(new Set(titles).size).toBe(titles.length);
  });

  it("gives every indexed page a unique, substantive description", () => {
    const descriptions = indexablePages().map((page) => page.description);
    for (const page of indexablePages()) {
      expect(page.description, page.path).toBeTruthy();
      expect(page.description!.length, page.path).toBeGreaterThanOrEqual(50);
      expect(page.description!.length, page.path).toBeLessThanOrEqual(200);
    }
    expect(new Set(descriptions).size).toBe(descriptions.length);
  });

  it("builds per-page title, canonical and JSON-LD", () => {
    const faq = indexablePages().find((page) => page.path === "/docs/faq")!;
    expect(pageMeta(faq)).toMatchObject({
      title: "FAQ | InnoMight Labs",
      canonical: "https://innomightlabs.com/docs/faq",
      image: "https://innomightlabs.com/icon-512.png",
    });
    const home = indexablePages().find((page) => page.path === "/")!;
    expect(pageMeta(home).canonical).toBe("https://innomightlabs.com/");
    const ld = JSON.parse(pageJsonLd(faq));
    expect(ld["@graph"][0]).toMatchObject({ "@type": "WebPage", url: "https://innomightlabs.com/docs/faq" });
    expect(JSON.parse(pageJsonLd(home))["@graph"].map((n: { "@type": string }) => n["@type"]))
      .toContain("SoftwareApplication");
  });

  it("has no duplicate paths", () => {
    const paths = PUBLIC_PAGES.map((page) => page.path);
    expect(new Set(paths).size).toBe(paths.length);
  });

  it("writes absolute, escaped URLs", () => {
    const xml = buildSitemap(["/", "/docs/a&b"], "https://example.com");

    expect(xml).toContain("<loc>https://example.com/</loc>");
    expect(xml).toContain("<loc>https://example.com/docs/a&amp;b</loc>");
    expect(xml.startsWith('<?xml version="1.0" encoding="UTF-8"?>')).toBe(true);
    expect(xml).not.toContain("xml-stylesheet");
  });

  it("points robots.txt at the sitemap", () => {
    expect(buildRobotsTxt("https://example.com")).toContain("Sitemap: https://example.com/sitemap.xml");
  });
});
