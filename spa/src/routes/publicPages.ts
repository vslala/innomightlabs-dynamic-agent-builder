/**
 * Every route a signed-out visitor can open.
 *
 * This list is the single source for three things: the public `<Route>`s in
 * App.tsx, `sitemap.xml`, and the per-page copies of `index.html` the build
 * writes so GitHub Pages answers those URLs with 200 instead of its 404 redirect.
 * App.tsx maps each path to its page with a `Record<PublicPath, ...>`, so a page
 * cannot be routed without being listed here, or listed without being routed.
 *
 * Set `indexed: false` for pages search engines should skip (sign-in, payment
 * returns). Paths with a `:param` are routed but never listed in the sitemap.
 * Indexed pages carry a `title` and `section`, which the /sitemap page lists,
 * plus a `description` the build plugin injects into that page's HTML shell
 * (title, meta description, canonical, Open Graph, Twitter card, JSON-LD).
 * Dashboard/auth/app routes are deliberately absent: they get no shell,
 * no sitemap entry and no SEO metadata from here.
 */

import { FEATURES } from './features';

export type SitemapSection = "Product" | "Documentation" | "Legal";

export interface PublicPage {
  path: string;
  indexed: boolean;
  title?: string;
  section?: SitemapSection;
  /** Search/social description for indexed pages; injected at build time. */
  description?: string;
}

export const SITE_ORIGIN = "https://innomightlabs.com";

export const PUBLIC_PAGES = [
  { path: "/", indexed: true, title: "Home", section: "Product", description: "Automate customer enquiries, lead capture and business workflows with Innomight Labs. Book a free, personalised 60-minute AI discovery session." },
  ...FEATURES.map(feature => ({
    path: feature.path,
    indexed: true,
    title: feature.title,
    section: 'Product' as const,
    description: feature.seoDescription,
  })),
  { path: "/book-demo", indexed: true, title: "Free AI Discovery Session", section: "Product", description: "Request a free 60-minute AI discovery session with Innomight Labs. Explore business automation opportunities and see a tailored demonstration." },
  { path: "/pricing", indexed: true, title: "Pricing", section: "Product", description: "InnomightLabs pricing: start free with the whole AI agent platform, then scale with paid plans for agents, knowledge bases, automations and chat widgets." },
  { path: "/downloads", indexed: true, title: "Downloads", section: "Product", description: "Download InnomightLabs apps and plugins, including the Innomight AI Search plugin for WordPress." },
  { path: "/downloads/plugins/wordpress-ai-search", indexed: true, title: "Innomight AI Search for WordPress", section: "Product", description: "Innomight AI Search for WordPress: add AI-powered search and answers grounded in your own site content to your WordPress website." },
  { path: "/downloads/plugins/:pluginId", indexed: false },
  { path: "/whats-new", indexed: true, title: "What's New", section: "Product", description: "What is new in InnomightLabs: the latest AI agent platform features, skills, connectors and improvements." },
  { path: "/contact", indexed: true, title: "Contact", section: "Product", description: "Contact Innomight Labs about building AI agents, knowledge bases, automations and chat widgets for your team." },
  { path: "/docs/quick-start", indexed: true, title: "Quick Start", section: "Documentation", description: "InnomightLabs quick start: create your first AI agent, connect a knowledge base and embed a chat widget on your website." },
  { path: "/docs/automations", indexed: true, title: "Automations Guide", section: "Documentation", description: "InnomightLabs automations documentation: run AI agents on a schedule or trigger, with every run recorded and auditable." },
  { path: "/docs/agent-to-agent", indexed: true, title: "Agent2Agent", section: "Documentation", description: "InnomightLabs Agent2Agent documentation: let AI agents collaborate and hand work to each other safely." },
  { path: "/docs/public-api", indexed: true, title: "Public API", section: "Documentation", description: "InnomightLabs public API documentation: call your AI agents from your own systems and embed them anywhere." },
  { path: "/docs/faq", indexed: true, title: "FAQ", section: "Documentation", description: "InnomightLabs frequently asked questions about AI agents, memory, knowledge bases, connectors, pricing and embedding." },
  { path: "/legal/terms", indexed: true, title: "Terms of Service", section: "Legal", description: "InnomightLabs Terms of Service for the AI agent platform operated by Innomight Labs Ltd." },
  { path: "/legal/privacy", indexed: true, title: "Privacy Policy", section: "Legal", description: "InnomightLabs Privacy Policy: how Innomight Labs Ltd collects, uses and protects your data." },
  { path: "/legal/pricing", indexed: true, title: "Pricing Policy", section: "Legal", description: "InnomightLabs Pricing Policy: how plans, billing, renewals and refunds work." },
  { path: "/sitemap", indexed: true, title: "Sitemap", section: "Product", description: "Sitemap of public InnomightLabs pages: product, features, pricing, documentation and legal pages." },
  { path: "/login", indexed: false },
  { path: "/login-success", indexed: false },
  { path: "/invitations/accept", indexed: false },
  { path: "/payments/success", indexed: false },
  { path: "/payments/cancel", indexed: false },
] as const satisfies readonly PublicPage[];

export type PublicPath = (typeof PUBLIC_PAGES)[number]["path"];

/** The pages that belong in the sitemap: indexable and with a fixed path. */
export function indexablePages(pages: readonly PublicPage[] = PUBLIC_PAGES): PublicPage[] {
  return pages.filter((page) => page.indexed && !page.path.includes(":"));
}

export function indexablePaths(pages: readonly PublicPage[] = PUBLIC_PAGES): string[] {
  return indexablePages(pages).map((page) => page.path);
}

export function buildSitemap(paths: string[], origin: string = SITE_ORIGIN): string {
  const urls = paths.map((path) => `  <url>\n    <loc>${escapeXml(origin + path)}</loc>\n  </url>`);
  return [
    // No XSL stylesheet: browsers are removing XSLT. People read /sitemap instead.
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">',
    ...urls,
    "</urlset>",
    "",
  ].join("\n");
}

export function buildRobotsTxt(origin: string = SITE_ORIGIN): string {
  return [
    "User-agent: *",
    "Disallow: /dashboard",
    "Disallow: /login-success",
    "Disallow: /invitations/",
    "Disallow: /payments/",
    "",
    `Sitemap: ${origin}/sitemap.xml`,
    "",
  ].join("\n");
}

export interface PageMeta {
  title: string;
  description: string;
  canonical: string;
  image: string;
}

const BRAND = "InnoMight Labs";
const HOME_TITLE = "InnoMight Labs | AI Automation for Businesses";

/** Search/social metadata for an indexed public page. */
export function pageMeta(page: PublicPage, origin: string = SITE_ORIGIN): PageMeta {
  const title = page.path === "/" ? HOME_TITLE : `${page.title ?? BRAND} | ${BRAND}`;
  return {
    title,
    description: page.description ?? "",
    canonical: origin + page.path,
    image: `${origin}/icon-512.png`,
  };
}

/**
 * What a route's document head says. An indexed page has its own; everything else (the dashboard, sign-in) carries
 * the home page's title and description and claims no canonical address.
 */
export function headFor(pathname: string): { title: string; description: string; canonical: string | null } {
  const path = pathname.replace(/(.)\/$/, "$1");
  const pages = indexablePages();
  const page = pages.find((candidate) => candidate.path === path);
  const { title, description, canonical } = pageMeta(page ?? pages[0]);
  return { title, description, canonical: page ? canonical : null };
}

/** JSON-LD structured data for an indexed public page (WebPage + publisher). */
export function pageJsonLd(page: PublicPage, origin: string = SITE_ORIGIN): string {
  const meta = pageMeta(page, origin);
  const graph: Record<string, unknown>[] = [
    {
      "@type": "WebPage",
      name: meta.title,
      description: meta.description,
      url: meta.canonical,
      isPartOf: { "@type": "WebSite", name: BRAND, url: `${origin}/` },
      publisher: { "@type": "Organization", name: "Innomight Labs Ltd", url: `${origin}/` },
    },
  ];
  if (page.path === "/") {
    graph.push({
      "@type": "SoftwareApplication",
      name: "InnomightLabs",
      applicationCategory: "BusinessApplication",
      operatingSystem: "Web",
      url: meta.canonical,
      description: meta.description,
      offers: { "@type": "Offer", price: "0", priceCurrency: "GBP" },
    });
  }
  // Escape "<" so a description can never close the script element early.
  return JSON.stringify({ "@context": "https://schema.org", "@graph": graph }).replace(/</g, "\\u003c");
}

function escapeXml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}
