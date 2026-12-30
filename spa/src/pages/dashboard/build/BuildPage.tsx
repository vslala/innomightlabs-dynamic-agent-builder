import { useEffect, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { ChevronRight, Hammer, MessageSquare, Package } from "lucide-react";
import { SchemaForm } from "../../../components/forms";
import {
  Alert,
  AlertDescription,
  Button,
  Panel,
  PanelBody,
  PanelHeader,
  PanelTitle,
  Pill,
  Spinner,
  StatusBadge,
  Switch,
  Tabs,
  TabsContent,
  TabsList,
  TabsTrigger,
  Textarea,
} from "../../../components/ui";
import { builderApiService, type BuilderSession } from "../../../services/builder/BuilderApiService";
import { kitApiService, type KitAccess, type KitSummary } from "../../../services/kits/KitApiService";
import type { FormSchema, FormValue } from "../../../types/form";
import { EXAMPLE_GOALS, startingModel } from "./buildStart";
import { kitContents, kitStatus, visibleKits } from "./kitView";
import styles from "./BuildPage.module.css";

const ACCESS_BADGES: Partial<Record<KitAccess, string>> = { shared: "Shared with you", admin: "Admin view" };

export function BuildPage() {
  const navigate = useNavigate();
  const [form, setForm] = useState<FormSchema | null>(null);
  const [sessions, setSessions] = useState<BuilderSession[] | null>(null);
  const [goal, setGoal] = useState("");
  const [kits, setKits] = useState<KitSummary[] | null>(null);
  const [showRemoved, setShowRemoved] = useState(false);
  const [starting, setStarting] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    builderApiService.getSessionForm().then(setForm).catch((err) => {
      console.error("Error loading the build form:", err);
      setError("Couldn't load the build form. Please try again.");
    });
    builderApiService.listSessions().then(setSessions).catch((err) => {
      console.error("Error loading builds:", err);
      setSessions([]);
    });
    kitApiService.listKits().then(setKits).catch((err) => {
      console.error("Error loading kits:", err);
      setKits([]);
    });
  }, []);

  const handleStart = async (values: Record<string, FormValue>) => {
    const provider = typeof values.agent_provider === "string" ? values.agent_provider : "";
    const model = typeof values.agent_model === "string" ? values.agent_model : "";
    setStarting(true);
    setError(null);
    try {
      const session = await builderApiService.createSession(provider, model);
      // The goal is sent as the first message, so Ila starts on it straight away
      navigate(`/dashboard/conversations/${session.conversation_id}`, {
        state: goal.trim() ? { initialMessage: goal.trim() } : undefined,
      });
    } catch (err) {
      console.error("Error starting a build:", err);
      setError(err instanceof Error ? err.message : "Couldn't start building. Please try again.");
      setStarting(false);
    }
  };

  const shownKits = kits === null ? null : visibleKits(kits, showRemoved);

  return (
    <div className={styles.page}>
      <header className={styles.header}>
        <Hammer className={styles.headerIcon} aria-hidden="true" />
        <div>
          <h2 className={styles.title}>Build with Ila</h2>
          <p className={styles.subtitle}>
            Tell Ila what you need, and she'll set it up for you: an agent for your website, a knowledge base from
            your site, a chat widget. She shows you the plan and builds only when you approve it.
          </p>
        </div>
      </header>

      {error && (
        <Alert variant="error">
          <AlertDescription>{error}</AlertDescription>
        </Alert>
      )}

      <div className={styles.columns}>
        <Panel>
          <PanelHeader>
            <PanelTitle>Start a new build</PanelTitle>
          </PanelHeader>
          <PanelBody className={styles.stack}>
            <div className={styles.goal}>
              <label htmlFor="build-goal" className={styles.goalLabel}>What do you want to build?</label>
              <Textarea
                id="build-goal"
                rows={3}
                value={goal}
                onChange={(event) => setGoal(event.target.value)}
                placeholder="Describe it in your own words, or pick a starting point below"
              />
              <div className={styles.examples}>
                {EXAMPLE_GOALS.map((example) => (
                  <Button
                    key={example.label}
                    type="button"
                    variant="outline"
                    size="sm"
                    aria-pressed={goal === example.goal}
                    className={styles.example}
                    onClick={() => setGoal(example.goal)}
                  >
                    {example.label}
                  </Button>
                ))}
              </div>
            </div>
            <p className={styles.note}>
              Ila runs on one of your providers, like your own agents do. Choose the model she should think with.
            </p>
            {/* The form reads its starting values once, so it waits for the last build's */}
            {form && sessions && (
              <SchemaForm
                schema={form}
                initialValues={startingModel(form, sessions[0])}
                onSubmit={handleStart}
                submitLabel={starting ? "Starting…" : "Start building"}
                isLoading={starting}
              />
            )}
          </PanelBody>
        </Panel>

        <Panel>
          <Tabs defaultValue="kits">
            <PanelHeader className={styles.tabsHeader}>
              <PanelTitle>Your builds</PanelTitle>
              <TabsList>
                <TabsTrigger value="kits">Kits{shownKits && shownKits.length > 0 ? ` (${shownKits.length})` : ""}</TabsTrigger>
                <TabsTrigger value="conversations">Conversations</TabsTrigger>
              </TabsList>
            </PanelHeader>
            <PanelBody>
              <TabsContent value="kits">
                {kits?.some((kit) => kit.status === "removed") && (
                  <label className={styles.removedFilter}>
                    <Switch checked={showRemoved} onCheckedChange={setShowRemoved} />
                    Show removed kits
                  </label>
                )}
                {shownKits === null ? (
                  <p role="status" className={styles.loading}>
                    <Spinner size="sm" aria-hidden="true" />
                    Loading your kits…
                  </p>
                ) : shownKits.length === 0 && kits && kits.length > 0 ? (
                  <p className={styles.note}>No active kits. Turn on "Show removed kits" to see the removed ones.</p>
                ) : shownKits.length === 0 ? (
                  <p className={styles.note}>
                    No kits yet. Everything Ila builds for you becomes a kit: its agents, knowledge bases and widgets,
                    kept together so you can change, roll back or remove them as one.
                  </p>
                ) : (
                  <ul className={styles.sessions}>
                    {shownKits.map((kit) => {
                      const status = kitStatus(kit);
                      return (
                        <li key={kit.kit_id}>
                          <Link to={`/dashboard/build/kits/${kit.kit_id}`} className={styles.kit}>
                            <Package className={styles.sessionIcon} aria-hidden="true" />
                            <span className={styles.kitText}>
                              <span className={styles.kitTitle}>{kit.title}</span>
                              <span className={styles.sessionMeta}>{kitContents(kit.counts)}</span>
                            </span>
                            {ACCESS_BADGES[kit.access] && (
                              <Pill size="sm" variant="secondary">{ACCESS_BADGES[kit.access]}</Pill>
                            )}
                            <StatusBadge size="sm" status={status.status} label={status.label} />
                            <ChevronRight className={styles.sessionIcon} aria-hidden="true" />
                          </Link>
                        </li>
                      );
                    })}
                  </ul>
                )}
              </TabsContent>
              <TabsContent value="conversations">
                {!sessions?.length ? (
                  <p className={styles.note}>Nothing yet. Your conversations with Ila will appear here.</p>
                ) : (
                  <ul className={styles.sessions}>
                    {sessions.map((session) => (
                      <li key={session.conversation_id}>
                        <Link to={`/dashboard/conversations/${session.conversation_id}`} className={styles.session}>
                          <MessageSquare className={styles.sessionIcon} aria-hidden="true" />
                          <span>{new Date(session.created_at).toLocaleString()}</span>
                          <span className={styles.sessionMeta}>
                            {session.kit_id ? "Built" : "In progress"} · {session.provider}
                          </span>
                        </Link>
                      </li>
                    ))}
                  </ul>
                )}
              </TabsContent>
            </PanelBody>
          </Tabs>
        </Panel>
      </div>
    </div>
  );
}
