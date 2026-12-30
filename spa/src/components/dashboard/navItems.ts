import {
  Archive,
  Bot,
  Database,
  Hammer,
  Home,
  MessageSquare,
  Plug,
  Settings,
  ShieldCheck,
  Sparkles,
  UserPlus,
  Workflow,
} from "lucide-react";

/** The dashboard's sections, in the order the sidebar lists them and ⌘K offers them. */
export const navItems = [
  { to: "/dashboard", icon: Home, label: "Overview" },
  { to: "/dashboard/build", icon: Hammer, label: "Build with Ila" },
  { to: "/dashboard/agents", icon: Bot, label: "Agents" },
  { to: "/dashboard/automations", icon: Workflow, label: "Automations" },
  { to: "/dashboard/leads", icon: UserPlus, label: "Leads" },
  { to: "/dashboard/conversations", icon: MessageSquare, label: "Conversations" },
  { to: "/dashboard/artifacts", icon: Archive, label: "Artifacts" },
  { to: "/dashboard/knowledge-bases", icon: Database, label: "Knowledge Bases" },
  { to: "/dashboard/connectors", icon: Plug, label: "Connectors" },
  { to: "/dashboard/iam", icon: ShieldCheck, label: "IAM" },
  { to: "/dashboard/whats-new", icon: Sparkles, label: "What's New" },
  { to: "/dashboard/settings", icon: Settings, label: "Settings" },
];
