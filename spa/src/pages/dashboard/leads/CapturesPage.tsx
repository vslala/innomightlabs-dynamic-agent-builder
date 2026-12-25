import { useEffect, useMemo, useRef, useState } from "react";
import { useSearchParams } from "react-router-dom";
import { ArrowLeft, Inbox, Lock } from "lucide-react";
import {
  Alert,
  AlertDescription,
  Button,
  InlineEmptyState,
  LinkButton,
  Pill,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
  Spinner,
  Switch,
} from "../../../components/ui";
import { agentApiService } from "../../../services/agents/AgentApiService";
import { leadsApiService } from "../../../services/leads";
import type { Capture, CaptureFilters, CapturePage, LeadForm, LeadStatus } from "../../../types/leads";
import { CaptureDetail } from "./CaptureDetail";
import { leadsErrorMessage } from "./errors";
import { canMerge } from "./merge";
import { MergeDialog } from "./MergeDialog";
import { captureHeadline, filtersFromSearch, formatWhen, searchFromFilters } from "./leads";
import styles from "./Leads.module.css";
import { platform } from "../../../platform";

const ALL = "all";

interface Choices {
  agents: { id: string; name: string }[];
  forms: LeadForm[];
  statuses: LeadStatus[];
}

export function CapturesPage() {
  const [search, setSearch] = useSearchParams();
  const filters = useMemo(() => filtersFromSearch(search), [search]);
  const [choices, setChoices] = useState<Choices>({ agents: [], forms: [], statuses: [] });
  const [page, setPage] = useState<CapturePage | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const selectedButton = useRef<HTMLButtonElement | null>(null);
  const [dragged, setDragged] = useState<Capture | null>(null);
  const [dropTargetId, setDropTargetId] = useState<string | null>(null);
  const [merging, setMerging] = useState<{ first: Capture; second: Capture } | null>(null);

  useEffect(() => {
    void Promise.all([agentApiService.listAgents({ usage: false }), leadsApiService.listForms(), leadsApiService.getSettings()])
      .then(([agents, forms, settings]) => setChoices({
        agents: agents.map((agent) => ({ id: agent.agent_id, name: agent.agent_name })),
        forms,
        statuses: settings.statuses,
      }))
      .catch(() => undefined); // The filters just stay empty; the list below reports its own failure
  }, []);

  useEffect(() => {
    let current = true;
    setLoading(true);
    setError(null);
    leadsApiService.listCaptures(filters)
      .then((loaded) => { if (current) setPage(loaded); })
      .catch((err) => { if (current) setError(leadsErrorMessage(err, "Leads couldn't be loaded.")); })
      .finally(() => { if (current) setLoading(false); });
    return () => { current = false; };
  }, [filters]);

  const filterBy = (change: Partial<CaptureFilters>) => {
    setSelectedId(null);
    setSearch(searchFromFilters({ ...filters, ...change }));
  };

  const loadMore = async () => {
    if (!page?.next_cursor) return;
    setLoading(true);
    try {
      const more = await leadsApiService.listCaptures(filters, page.next_cursor);
      setPage({ ...more, items: [...page.items, ...more.items] });
    } catch (err) {
      setError(leadsErrorMessage(err, "More leads couldn't be loaded."));
    } finally {
      setLoading(false);
    }
  };

  const replace = (updated: Capture) =>
    setPage((current) => current && { ...current, items: current.items.map((item) => (item.capture_id === updated.capture_id ? updated : item)) });
  const forget = (captureId: string) => {
    setSelectedId(null);
    setPage((current) => current && { ...current, items: current.items.filter((item) => item.capture_id !== captureId) });
  };

  const endDrag = () => {
    setDragged(null);
    setDropTargetId(null);
  };
  const merged = (result: Capture, removedId: string) => {
    setMerging(null);
    setSelectedId((current) => (current === removedId ? result.capture_id : current));
    setPage((current) => current && {
      ...current,
      items: current.items
        .filter((item) => item.capture_id !== removedId)
        .map((item) => (item.capture_id === result.capture_id ? result : item)),
    });
  };

  const captures = page?.items ?? [];
  const selected = captures.find((capture) => capture.capture_id === selectedId) ?? null;
  const agentName = (agentId: string) => choices.agents.find((agent) => agent.id === agentId)?.name ?? "Unknown agent";
  const statusLabel = (key: string) => choices.statuses.find((status) => status.key === key)?.label ?? key;

  return (
    <section className={styles.content} aria-labelledby="leads-heading" aria-busy={loading} data-selected={Boolean(selected)}>
      <div className={styles.toolbar}>
        <div>
          <h2 id="leads-heading" className={styles.heading}>Leads</h2>
          <p className={styles.muted}>Drag one lead onto another from the same form to merge them.</p>
        </div>
        <div className={styles.filters}>
          <FilterSelect label="Agent" value={filters.agent_id} onChange={(agent_id) => filterBy({ agent_id })}
            options={choices.agents.map((agent) => ({ value: agent.id, label: agent.name }))} />
          <FilterSelect label="Form" value={filters.form} onChange={(form) => filterBy({ form })}
            options={choices.forms.map((form) => ({ value: form.slug, label: form.name }))} />
          <FilterSelect label="Status" value={filters.status} onChange={(status) => filterBy({ status })}
            options={choices.statuses.map((status) => ({ value: status.key, label: status.label }))} />
          <label className={styles.toggle}>
            <Switch checked={Boolean(filters.include_tests)} aria-label="Show test leads"
              onCheckedChange={(include_tests) => filterBy({ include_tests })} />
            Test leads
          </label>
        </div>
      </div>

      {page && page.locked_count > 0 && (
        <Alert variant="warning">
          <AlertDescription>
            <Lock aria-hidden="true" /> {page.locked_count} more lead{page.locked_count === 1 ? "" : "s"} came in after your
            plan's monthly limit. They are kept, and you'll see them once you upgrade.
          </AlertDescription>
          {platform().commerce.canSellSubscriptions && <LinkButton to="/pricing" size="sm">Upgrade</LinkButton>}
        </Alert>
      )}
      {error && <Alert variant="error"><AlertDescription>{error}</AlertDescription></Alert>}
      {loading && !page && <p role="status" className={styles.muted}><Spinner size="sm" aria-hidden="true" /> Loading leads…</p>}
      {page && captures.length === 0 && !error && (
        <div className={styles.panel}>
          <div className={styles.panelBody}>
            <InlineEmptyState icon={Inbox} title="No leads yet"
              description="Create a form under Forms, add its macro to an agent's instructions, and install Lead Capture on that agent." />
          </div>
        </div>
      )}

      {captures.length > 0 && (
        <div className={styles.split} data-selected={Boolean(selected)}>
          <div className={`${styles.panel} ${styles.listPane}`}>
            <ul className={styles.list} aria-label="Leads">
              {captures.map((capture) => (
                <li key={capture.capture_id} draggable className={styles.draggableRow}
                  data-drop-target={dropTargetId === capture.capture_id}
                  onDragStart={(event) => {
                    event.dataTransfer.setData("text/plain", capture.capture_id); // Firefox won't drag without data
                    event.dataTransfer.effectAllowed = "move";
                    setDragged(capture);
                  }}
                  onDragOver={(event) => {
                    if (!dragged || !canMerge(capture, dragged)) return;
                    event.preventDefault();
                    setDropTargetId(capture.capture_id);
                  }}
                  onDragLeave={() => setDropTargetId(null)}
                  onDrop={(event) => {
                    event.preventDefault();
                    if (dragged && canMerge(capture, dragged)) setMerging({ first: capture, second: dragged });
                    endDrag();
                  }}
                  onDragEnd={endDrag}>
                  <Button type="button" variant="ghost" className={styles.rowButton} aria-current={capture.capture_id === selectedId}
                    onClick={(event) => {
                      selectedButton.current = event.currentTarget;
                      setSelectedId(capture.capture_id);
                    }}>
                    <span className={styles.rowTitle}>{captureHeadline(capture)}</span>
                    <Pill size="sm" variant="secondary">{statusLabel(capture.status)}</Pill>
                    <span className={styles.rowMeta}>
                      {capture.form_name} · {agentName(capture.agent_id)} · <time dateTime={capture.created_at}>{formatWhen(capture.created_at)}</time>
                      {capture.source === "dashboard" && " · test"}
                    </span>
                  </Button>
                </li>
              ))}
            </ul>
            {page?.next_cursor && (
              <div className={styles.footer}>
                <Button type="button" variant="outline" size="sm" disabled={loading} onClick={() => void loadMore()}>Load more</Button>
              </div>
            )}
          </div>
          {selected ? (
            <div className={styles.detailPane}>
              <Button type="button" variant="ghost" className={styles.backButton} onClick={() => {
                setSelectedId(null);
                requestAnimationFrame(() => selectedButton.current?.focus());
              }}>
                <ArrowLeft aria-hidden="true" />Back to leads
              </Button>
              <CaptureDetail key={selected.capture_id} capture={selected} agentName={agentName(selected.agent_id)}
                statuses={choices.statuses} onChange={replace} onDelete={forget}
                mergeable={captures.filter((item) => canMerge(selected, item))}
                onMerge={(other) => setMerging({ first: selected, second: other })} />
            </div>
          ) : (
            <div className={`${styles.panel} ${styles.emptyDetail}`}><div className={styles.panelBody}><p className={styles.muted}>Select a lead to see everything it holds.</p></div></div>
          )}
        </div>
      )}
      {merging && (
        <MergeDialog first={merging.first} second={merging.second} onClose={() => setMerging(null)} onMerged={merged} />
      )}
    </section>
  );
}

interface FilterSelectProps {
  label: string;
  value: string | undefined;
  options: { value: string; label: string }[];
  onChange: (value: string | undefined) => void;
}

function FilterSelect({ label, value, options, onChange }: FilterSelectProps) {
  return (
    <Select value={value ?? ALL} onValueChange={(next) => onChange(next === ALL ? undefined : next)}>
      <SelectTrigger className={styles.filter} aria-label={label}><SelectValue /></SelectTrigger>
      <SelectContent>
        <SelectItem value={ALL}>Any {label.toLowerCase()}</SelectItem>
        {options.map((option) => <SelectItem key={option.value} value={option.value}>{option.label}</SelectItem>)}
      </SelectContent>
    </Select>
  );
}
