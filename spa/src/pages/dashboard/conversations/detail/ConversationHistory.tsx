import { useEffect, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { Loader2, SquarePen, Trash2 } from "lucide-react";
import { Button } from "../../../../components/ui/button";
import { ConfirmationDialog } from "../../../../components/ui/confirmation-dialog";
import { SearchInput } from "../../../../components/ui/search-input";
import { conversationApiService } from "../../../../services/conversations";
import type { ConversationResponse } from "../../../../types/conversation";
import { userVisibleConversations } from "../../../../utils/conversations";
import { cn } from "../../../../lib/utils";
import { groupByRecency } from "../recency";
import styles from "./ConversationHistory.module.css";

const PAGE_SIZE = 40;

interface ConversationHistoryProps {
  /** The open conversation, as the page holds it, so a new title shows here without a reload. */
  current: ConversationResponse;
  /** Changes when a reply finishes, so the list picks up new order and titles. */
  refreshKey: number;
}

/** The other chats, beside the open one: start a new chat, search, switch or delete without leaving. */
export function ConversationHistory({ current, refreshKey }: ConversationHistoryProps) {
  const navigate = useNavigate();
  const [conversations, setConversations] = useState<ConversationResponse[] | null>(null);
  const [cursor, setCursor] = useState<string | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);
  const [query, setQuery] = useState("");
  const [doomed, setDoomed] = useState<ConversationResponse | null>(null);
  const [deleting, setDeleting] = useState(false);

  useEffect(() => {
    let live = true;
    conversationApiService
      .listConversations(PAGE_SIZE)
      .then((page) => {
        if (!live) return;
        setConversations(userVisibleConversations(page.items));
        setCursor(page.next_cursor);
      })
      .catch((err) => {
        console.error("Error loading conversation history:", err);
        if (live) setConversations((shown) => shown ?? []);
      });
    return () => {
      live = false;
    };
  }, [refreshKey]);

  const loadMore = async () => {
    if (!cursor) return;
    setLoadingMore(true);
    try {
      const page = await conversationApiService.listConversations(PAGE_SIZE, cursor);
      setConversations((shown) => [...(shown ?? []), ...userVisibleConversations(page.items)]);
      setCursor(page.next_cursor);
    } catch (err) {
      console.error("Error loading more conversations:", err);
    } finally {
      setLoadingMore(false);
    }
  };

  const confirmDelete = async () => {
    if (!doomed) return;
    setDeleting(true);
    try {
      await conversationApiService.deleteConversation(doomed.conversation_id);
      setConversations((shown) => shown?.filter((c) => c.conversation_id !== doomed.conversation_id) ?? null);
      if (doomed.conversation_id === current.conversation_id) navigate("/dashboard/conversations");
      setDoomed(null);
    } catch (err) {
      console.error("Error deleting conversation:", err);
    } finally {
      setDeleting(false);
    }
  };

  const needle = query.trim().toLowerCase();
  const matching = (conversations ?? [])
    .map((c) => (c.conversation_id === current.conversation_id ? current : c))
    .filter((c) => c.title.toLowerCase().includes(needle));

  return (
    <aside className={styles.history} aria-label="Chat history">
      <div className={styles.top}>
        <Button variant="outline" className={styles.newChat} onClick={() => navigate("/dashboard/conversations")}>
          <SquarePen />
          New chat
        </Button>
        <SearchInput
          value={query}
          onChange={(event) => setQuery(event.target.value)}
          placeholder="Search chats"
          aria-label="Search chats"
        />
      </div>

      <nav className={styles.list}>
        {conversations === null ? (
          <Loader2 className={styles.spinner} />
        ) : matching.length === 0 ? (
          <p className={styles.empty}>{needle ? "No matching chats" : "No chats yet"}</p>
        ) : (
          groupByRecency(matching).map((group) => (
            <section key={group.label}>
              <h2 className={styles.group}>{group.label}</h2>
              {group.conversations.map((conversation) => {
                const active = conversation.conversation_id === current.conversation_id;
                return (
                  <div key={conversation.conversation_id} className={cn(styles.item, active && styles.active)}>
                    <Link
                      to={`/dashboard/conversations/${conversation.conversation_id}`}
                      className={styles.link}
                      aria-current={active ? "page" : undefined}
                      title={conversation.title}
                    >
                      {conversation.title}
                    </Link>
                    <Button
                      variant="ghost"
                      size="icon"
                      className={styles.delete}
                      onClick={() => setDoomed(conversation)}
                      aria-label={`Delete ${conversation.title}`}
                    >
                      <Trash2 />
                    </Button>
                  </div>
                );
              })}
            </section>
          ))
        )}
        {cursor && (
          <Button variant="ghost" size="sm" className={styles.more} onClick={() => void loadMore()} disabled={loadingMore}>
            {loadingMore ? "Loading..." : "Show older chats"}
          </Button>
        )}
      </nav>

      <ConfirmationDialog
        open={Boolean(doomed)}
        onOpenChange={(open) => !open && setDoomed(null)}
        title="Delete Conversation"
        description={`Delete "${doomed?.title}"? All its messages will be lost. This cannot be undone.`}
        confirmText="Delete Conversation"
        variant="destructive"
        loading={deleting}
        loadingText="Deleting..."
        onConfirm={confirmDelete}
      />
    </aside>
  );
}
