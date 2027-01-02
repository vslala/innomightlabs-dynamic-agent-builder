/**
 * The module behind each indexable public page. App.tsx loads the page from here, and the prerender step
 * (scripts/prerender.mjs) follows `file` through the build manifest to link the page's stylesheets.
 */
import type { PublicPath } from "./publicPages";

interface PageModule {
  file: string;
  load: () => Promise<unknown>;
}

export const PUBLIC_PAGE_MODULES = {
  "/": { file: "src/pages/LandingPage.tsx", load: () => import("../pages/LandingPage") },
  "/features/ila": { file: "src/pages/features/IlaPage.tsx", load: () => import("../pages/features/IlaPage") },
  "/features/agents": { file: "src/pages/features/AgentsPage.tsx", load: () => import("../pages/features/AgentsPage") },
  "/features/leads": { file: "src/pages/features/LeadsPage.tsx", load: () => import("../pages/features/LeadsPage") },
  "/features/automations": { file: "src/pages/features/AutomationsPage.tsx", load: () => import("../pages/features/AutomationsPage") },
  "/pricing": { file: "src/pages/Pricing.tsx", load: () => import("../pages/Pricing") },
  "/book-demo": { file: "src/pages/BookDemo.tsx", load: () => import("../pages/BookDemo") },
  "/contact": { file: "src/pages/Contact.tsx", load: () => import("../pages/Contact") },
  "/downloads": { file: "src/pages/DownloadsPage.tsx", load: () => import("../pages/DownloadsPage") },
  "/downloads/plugins/wordpress-ai-search": { file: "src/pages/PluginDetailsPage.tsx", load: () => import("../pages/PluginDetailsPage") },
  "/docs/quick-start": { file: "src/pages/docs/QuickStart.tsx", load: () => import("../pages/docs/QuickStart") },
  "/docs/automations": { file: "src/pages/docs/Automations.tsx", load: () => import("../pages/docs/Automations") },
  "/docs/agent-to-agent": { file: "src/pages/docs/AgentToAgent.tsx", load: () => import("../pages/docs/AgentToAgent") },
  "/docs/public-api": { file: "src/pages/docs/PublicApi.tsx", load: () => import("../pages/docs/PublicApi") },
  "/docs/faq": { file: "src/pages/docs/FAQ.tsx", load: () => import("../pages/docs/FAQ") },
  "/whats-new": { file: "src/pages/whats-new/WhatsNew.tsx", load: () => import("../pages/whats-new/WhatsNew") },
  "/legal/terms": { file: "src/pages/legal/Terms.tsx", load: () => import("../pages/legal/Terms") },
  "/legal/privacy": { file: "src/pages/legal/Privacy.tsx", load: () => import("../pages/legal/Privacy") },
  "/legal/pricing": { file: "src/pages/legal/PricingPolicy.tsx", load: () => import("../pages/legal/PricingPolicy") },
  "/sitemap": { file: "src/pages/sitemap/SitemapPage.tsx", load: () => import("../pages/sitemap/SitemapPage") },
} satisfies Partial<Record<PublicPath, PageModule>>;
