import { Link } from "react-router-dom";
import { Bug, ChevronLeft, Cpu, Maximize2, Minimize2, MoreVertical, PanelLeft, Pencil, Trash2 } from "lucide-react";
import { Button } from "../../../../components/ui/button";
import {
  DropdownMenu,
  DropdownMenuCheckboxItem,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "../../../../components/ui/dropdown-menu";
import styles from "./ConversationTopBar.module.css";

interface ConversationTopBarProps {
  title: string;
  agentName: string;
  /** The agent's page; absent where the agent has none, as with Ila. */
  agentHref?: string;
  description?: string | null;
  supportsImages: boolean;
  debugEnabled: boolean;
  /** Undefined where full screen means nothing, as on a phone, where the conversation already fills it. */
  expanded?: boolean;
  onBack: () => void;
  /** Shows or hides the chat history panel; absent where there's no room for it. */
  onToggleHistory?: () => void;
  onEdit: () => void;
  /** Given only where the conversation's model can be changed, as in a conversation with Ila. */
  onChangeModel?: () => void;
  onDelete: () => void;
  onDebugChange: (enabled: boolean) => void;
  onExpandedChange?: (expanded: boolean) => void;
}

/** The conversation's one bar: back, what it is and who answers, and everything else behind a menu. */
export function ConversationTopBar({
  title,
  agentName,
  agentHref,
  description,
  supportsImages,
  debugEnabled,
  expanded,
  onBack,
  onToggleHistory,
  onEdit,
  onChangeModel,
  onDelete,
  onDebugChange,
  onExpandedChange,
}: ConversationTopBarProps) {
  return (
    <header className={styles.bar}>
      <Button variant="ghost" size="icon" onClick={onBack} aria-label="Back to conversations" className={styles.iconButton}>
        <ChevronLeft className={styles.backIcon} />
      </Button>

      {onToggleHistory && (
        <Button variant="ghost" size="icon" onClick={onToggleHistory} aria-label="Toggle chat history" title="Chat history" className={styles.iconButton}>
          <PanelLeft className={styles.icon} />
        </Button>
      )}

      <div className={styles.text} title={description || undefined}>
        <h1 className={styles.title}>{title}</h1>
        <p className={styles.subtitle}>
          {agentHref ? (
            <Link to={agentHref} className={styles.agentLink}>
              {agentName}
            </Link>
          ) : (
            agentName
          )}
          {supportsImages && <span className={styles.badge}>Images</span>}
        </p>
      </div>

      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <Button variant="ghost" size="icon" aria-label="Conversation options" className={styles.iconButton}>
            <MoreVertical className={styles.icon} />
          </Button>
        </DropdownMenuTrigger>
        <DropdownMenuContent align="end">
          <DropdownMenuItem onSelect={onEdit}>
            <Pencil />
            Edit details
          </DropdownMenuItem>
          {onChangeModel && (
            <DropdownMenuItem onSelect={onChangeModel}>
              <Cpu />
              Change model
            </DropdownMenuItem>
          )}
          <DropdownMenuCheckboxItem checked={debugEnabled} onCheckedChange={onDebugChange}>
            <Bug />
            Show tool details
          </DropdownMenuCheckboxItem>
          {expanded !== undefined && onExpandedChange && (
            <DropdownMenuItem onSelect={() => onExpandedChange(!expanded)}>
              {expanded ? <Minimize2 /> : <Maximize2 />}
              {expanded ? "Exit full screen" : "Full screen"}
            </DropdownMenuItem>
          )}
          <DropdownMenuSeparator />
          <DropdownMenuItem destructive onSelect={onDelete}>
            <Trash2 />
            Delete conversation
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>
    </header>
  );
}
