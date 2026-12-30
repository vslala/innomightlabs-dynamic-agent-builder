import { useEffect, useMemo, useRef, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { Dialog, DialogContent, DialogDescription, DialogTitle, SearchInput } from "../ui";
import { AgentIcon } from "../AgentIcon";
import { agentApiService, type AgentResponse } from "../../services/agents/AgentApiService";
import { conversationApiService } from "../../services/conversations";
import { useFavoriteAgents } from "../../hooks/useFavoriteAgents";
import type { ConversationResponse } from "../../types/conversation";
import { userVisibleConversations } from "../../utils/conversations";
import { paletteSections, type PaletteItem } from "./paletteSections";
import styles from "./CommandPalette.module.css";

/** Chat titles are searched among this many of the newest. */
const SEARCHED_CHATS = 50;

interface CommandPaletteProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

/** ⌘K: go to an agent, a chat or a page, or start something, from anywhere in the dashboard. */
export function CommandPalette({ open, onOpenChange }: CommandPaletteProps) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className={styles.palette} hideClose>
        <DialogTitle className="sr-only">Search and jump to</DialogTitle>
        <DialogDescription className="sr-only">
          Type to search agents, chats and pages. Use the arrow keys to choose one and Enter to open it.
        </DialogDescription>
        {/* Mounted only while open, so it loads fresh agents, chats and favorites each time */}
        <PaletteBody close={() => onOpenChange(false)} />
      </DialogContent>
    </Dialog>
  );
}

function PaletteBody({ close }: { close: () => void }) {
  const navigate = useNavigate();
  const { favorites } = useFavoriteAgents();
  const [agents, setAgents] = useState<AgentResponse[]>([]);
  const [conversations, setConversations] = useState<ConversationResponse[]>([]);
  const [query, setQuery] = useState("");
  const [active, setActive] = useState(0);
  const list = useRef<HTMLDivElement>(null);

  // Pages and actions work straight away; agents and chats join them as they arrive
  useEffect(() => {
    agentApiService.listAgents().then(setAgents, (err) => console.error("Failed to load agents:", err));
    conversationApiService.listConversations(SEARCHED_CHATS).then(
      (page) => setConversations(userVisibleConversations(page.items)),
      (err) => console.error("Failed to load chats:", err),
    );
  }, []);

  const sections = useMemo(
    () => paletteSections(query, { agents, favorites, conversations }),
    [query, agents, favorites, conversations],
  );
  const items = sections.flatMap((section) => section.items);

  useEffect(() => {
    list.current?.querySelector('[aria-current="true"]')?.scrollIntoView({ block: "nearest" });
  }, [active]);

  const onKeyDown = (event: React.KeyboardEvent) => {
    if (event.key === "ArrowDown") {
      event.preventDefault();
      setActive((i) => Math.min(i + 1, items.length - 1));
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      setActive((i) => Math.max(i - 1, 0));
    } else if (event.key === "Enter" && items[active]) {
      close();
      navigate(items[active].to);
    }
  };

  let index = -1;
  return (
    <>
      <SearchInput
        autoFocus
        aria-label="Search agents, chats and pages"
        placeholder="Search agents, chats and pages…"
        value={query}
        onChange={(event) => {
          setQuery(event.target.value);
          setActive(0);
        }}
        onKeyDown={onKeyDown}
      />
      {items.length === 0 ? (
        <p className={styles.heading}>No matches</p>
      ) : (
        <div ref={list} className={styles.list}>
          {sections.map((section) => (
            <section key={section.heading}>
              <h3 className={styles.heading}>{section.heading}</h3>
              {section.items.map((item) => {
                const position = ++index;
                const isActive = position === active;
                return (
                  <Link
                    key={item.key}
                    to={item.to}
                    className={`${styles.row} ${isActive ? styles.active : ""}`}
                    aria-current={isActive ? "true" : undefined}
                    onClick={close}
                    // Moving, not entering: rows scrolling under a resting pointer must not steal the choice
                    onMouseMove={() => setActive(position)}
                  >
                    <ItemIcon item={item} />
                    <span className={styles.text}>
                      <span className={styles.label}>{item.label}</span>
                      {item.detail && <span className={styles.detail}>{item.detail}</span>}
                    </span>
                    {item.meta && <span className={styles.meta}>{item.meta}</span>}
                  </Link>
                );
              })}
            </section>
          ))}
        </div>
      )}
    </>
  );
}

function ItemIcon({ item }: { item: PaletteItem }) {
  if ("agentName" in item.icon) {
    return (
      <span className={`${styles.icon} ${styles.agentIcon}`}>
        <AgentIcon name={item.icon.agentName} className={styles.iconSvg} />
      </span>
    );
  }
  const Icon = item.icon;
  return (
    <span className={styles.icon}>
      <Icon className={styles.iconSvg} aria-hidden="true" />
    </span>
  );
}
