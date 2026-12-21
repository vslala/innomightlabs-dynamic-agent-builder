import { platform } from "../../../platform";

/** Where provider and MCP OAuth flows return after sign-in; `tab` picks the Connectors tab they land on. */
export function returnToConnectors(tab?: "social"): string {
  return platform().links.returnTo(`/dashboard/connectors${tab ? `?tab=${tab}` : ""}`);
}

export type ConnectorsTab = "mcp" | "social" | "mail";

/** The tab a Connectors URL asks for (`?tab=social`, `?tab=mail`); anything else is the MCPs tab. */
export function connectorsTabFromSearch(search: string): ConnectorsTab {
  const tab = new URLSearchParams(search).get("tab");
  return tab === "social" || tab === "mail" ? tab : "mcp";
}
