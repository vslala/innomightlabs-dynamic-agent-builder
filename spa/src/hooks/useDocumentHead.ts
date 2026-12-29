import { useEffect } from "react";
import { useLocation } from "react-router-dom";

import { headFor } from "../routes/publicPages";

/**
 * Keeps the tab's title, the description and the canonical link on the page being shown. The build writes the same
 * ones into each public page's file; this covers moving between pages without a load.
 */
export function useDocumentHead(): void {
  const { pathname } = useLocation();

  useEffect(() => {
    const { title, description, canonical } = headFor(pathname);
    document.title = title;
    document.querySelector('meta[name="description"]')?.setAttribute("content", description);

    let link = document.querySelector('link[rel="canonical"]');
    if (!canonical) {
      link?.remove();
      return;
    }
    if (!link) {
      link = document.head.appendChild(document.createElement("link"));
      link.setAttribute("rel", "canonical");
    }
    link.setAttribute("href", canonical);
  }, [pathname]);
}
