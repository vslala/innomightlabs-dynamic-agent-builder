import { Bot, MessageSquare, SquarePen, Workflow, type LucideIcon } from "lucide-react";
import { agentSummary, matchesQuery, recentAgents, sortAgents, timeAgo } from "../../pages/dashboard/agentDiscovery";
import type { AgentResponse } from "../../services/agents/AgentApiService";
import type { ConversationResponse } from "../../types/conversation";
import { navItems } from "./navItems";

export interface PaletteItem {
  key: string;
  label: string;
  to: string;
  detail?: string;
  meta?: string;
  /** Agents show their own icon, picked from the name. */
  icon: LucideIcon | { agentName: string };
}

export interface PaletteSection {
  heading: string;
  items: PaletteItem[];
}

export interface PaletteSources {
  agents: AgentResponse[];
  favorites: Set<string>;
  /** Newest first. */
  conversations: ConversationResponse[];
}

const RECENT_SIZE = 5;
const MAX_MATCHES = 6;

const ACTIONS: PaletteItem[] = [
  { key: "new-chat", label: "New chat", to: "/dashboard/conversations", icon: SquarePen },
  { key: "new-agent", label: "New agent", to: "/dashboard/agents/new", icon: Bot },
  { key: "browse-automations", label: "Automation templates", to: "/dashboard/automations/marketplace", icon: Workflow },
];

const PAGES: PaletteItem[] = navItems.map((item) => ({ key: item.to, label: item.label, to: item.to, icon: item.icon }));

function words(text: string): string[] {
  return text.toLowerCase().split(/\s+/).filter(Boolean);
}

/** Every word typed starts a word of the label: "know" finds Knowledge Bases, but "a" doesn't find everything with an a. */
function startsWords(label: string, query: string): boolean {
  const labelWords = words(label);
  return words(query).every((typed) => labelWords.some((word) => word.startsWith(typed)));
}

function containsWords(text: string, query: string): boolean {
  const haystack = text.toLowerCase();
  return words(query).every((typed) => haystack.includes(typed));
}

/** What ⌘K offers: somewhere to start when nothing is typed, else what matches. Empty sections are left out. */
export function paletteSections(query: string, { agents, favorites, conversations }: PaletteSources): PaletteSection[] {
  const agentNames = new Map(agents.map((agent) => [agent.agent_id, agent.agent_name]));
  const agentItem = (agent: AgentResponse): PaletteItem => ({
    key: agent.agent_id,
    label: agent.agent_name,
    to: `/dashboard/agents/${agent.agent_id}`,
    detail: agentSummary(agent),
    meta: agent.last_used_at ? timeAgo(agent.last_used_at) : undefined,
    icon: { agentName: agent.agent_name },
  });
  const chatItem = (chat: ConversationResponse): PaletteItem => ({
    key: chat.conversation_id,
    label: chat.title,
    to: `/dashboard/conversations/${chat.conversation_id}`,
    detail: agentNames.get(chat.agent_id),
    meta: timeAgo(chat.updated_at ?? chat.created_at),
    icon: MessageSquare,
  });

  let sections: PaletteSection[];
  if (words(query).length) {
    const matchingAgents = sortAgents(agents.filter((agent) => matchesQuery(agent, query)), "used");
    const matchingChats = conversations.filter((chat) => containsWords(chat.title, query));
    sections = [
      { heading: "Go to", items: [...ACTIONS, ...PAGES].filter((item) => startsWords(item.label, query)) },
      { heading: "Agents", items: matchingAgents.slice(0, MAX_MATCHES).map(agentItem) },
      { heading: "Chats", items: matchingChats.slice(0, MAX_MATCHES).map(chatItem) },
    ];
  } else {
    const starred = agents.filter((agent) => favorites.has(agent.agent_id));
    const recent = recentAgents(agents, RECENT_SIZE + starred.length)
      .filter((agent) => !favorites.has(agent.agent_id))
      .slice(0, RECENT_SIZE);
    sections = [
      { heading: "Actions", items: ACTIONS },
      { heading: "Favorite agents", items: starred.map(agentItem) },
      { heading: "Recent agents", items: recent.map(agentItem) },
      { heading: "Recent chats", items: conversations.slice(0, RECENT_SIZE).map(chatItem) },
      { heading: "Go to", items: PAGES },
    ];
  }
  return sections.filter((section) => section.items.length);
}
