export type AutomationStatus = "draft" | "active" | "disabled" | "deleted";
export type AutomationNodeType = "start" | "action" | "condition" | "final";
export type AutomationActionType = "skill_action" | "invoke_agent" | "send_email" | "webhook_call";
export type AutomationTriggerType = "manual" | "webhook" | "schedule" | "lead_captured";
export type AutomationRunStatus = "pending" | "running" | "succeeded" | "failed" | "cancelled";
export type AutomationNodeRunStatus = "pending" | "running" | "succeeded" | "failed" | "skipped";
export type AutomationEdgeLabel = "next" | "true" | "false" | "error" | string;

/** How the caller reaches it: their own, shared with them, or (admins) metadata only. */
export type AutomationAccess = "owner" | "shared" | "admin";

export interface AutomationResponse {
  automation_id: string;
  title: string;
  description?: string | null;
  status: AutomationStatus;
  version: number;
  account_id: string;
  owner_id: string;
  created_by: string;
  created_at: string;
  updated_at?: string | null;
  access: AutomationAccess;
}

export interface AutomationNodePosition {
  x?: number;
  y?: number;
  [key: string]: unknown;
}

export interface AutomationNode {
  node_id: string;
  automation_id: string;
  type: AutomationNodeType;
  name: string;
  /** Stable reference name used by smart values: {{ steps.<alias>.output.x }} */
  alias?: string | null;
  description?: string | null;
  position: AutomationNodePosition;
  config: Record<string, unknown>;
  created_at: string;
  updated_at?: string | null;
}

export interface AutomationEdge {
  edge_id: string;
  automation_id: string;
  source_node_id: string;
  target_node_id: string;
  label: AutomationEdgeLabel;
  condition?: string | null;
  created_at: string;
  updated_at?: string | null;
}

export interface AutomationTrigger {
  trigger_id: string;
  automation_id: string;
  type: AutomationTriggerType;
  name: string;
  enabled: boolean;
  entry_node_id: string;
  config: Record<string, unknown>;
  created_at: string;
  updated_at?: string | null;
}

export interface AutomationGraphResponse {
  automation: AutomationResponse;
  nodes: AutomationNode[];
  edges: AutomationEdge[];
  triggers: AutomationTrigger[];
}

export interface InvokeAgentActionConfig {
  action_type: "invoke_agent";
  agent_id: string;
  prompt_template: string;
  input: Record<string, unknown>;
}

export interface SkillActionConfig {
  action_type: "skill_action";
  installed_skill_id?: string | null;
  skill_id?: string | null;
  action: string;
  arguments: Record<string, unknown>;
}

export interface AutomationSkillConnector {
  connector_id: string;
  provider_name: string;
  required: boolean;
  connected: boolean;
  connect_path?: string | null;
}

export interface AutomationSkillResponse {
  installed_skill_id: string;
  skill_id: string;
  namespace: string;
  name: string;
  description: string;
  enabled: boolean;
  enabled_at: string;
  updated_at?: string | null;
  config: Record<string, unknown>;
  connectors: AutomationSkillConnector[];
}

export interface AutomationActionCatalogItem {
  action_type: "skill_action";
  skill_id: string;
  installed_skill_id?: string | null;
  skill_name: string;
  action: string;
  label: string;
  description: string;
  input_schema: Record<string, unknown>;
  action_form?: import("./form").FormSchema | null;
  available: boolean;
  configured: boolean;
  enabled: boolean;
  disabled_reason?: string | null;
  install_schema?: import("./form").FormSchema | null;
  connectors: AutomationSkillConnector[];
  /** Set when the action acts for the owner: a step running it asks for their approval when it is set up. */
  consent?: { title: string; warning?: string | null } | null;
}

export interface AutomationActionCatalogResponse {
  actions: AutomationActionCatalogItem[];
}

export interface ConditionNodeConfig {
  expression: string;
  true_label: "true";
  false_label: "false";
}

export interface CreateAutomationRequest {
  title: string;
  description?: string | null;
  status?: AutomationStatus;
}

export interface UpdateAutomationRequest {
  title?: string;
  description?: string | null;
  status?: AutomationStatus;
}

export interface CreateAutomationNodeRequest {
  node_id?: string | null;
  type: AutomationNodeType;
  name: string;
  alias?: string | null;
  description?: string | null;
  position?: AutomationNodePosition;
  config?: Record<string, unknown>;
}

export interface UpdateAutomationNodeRequest {
  type?: AutomationNodeType;
  name?: string;
  alias?: string | null;
  description?: string | null;
  position?: AutomationNodePosition;
  config?: Record<string, unknown>;
}

export interface SmartValuePreviewRequest {
  template: string;
  run_id?: string | null;
}

export type SmartValueTokenStatus = "resolved" | "empty" | "unknown" | "invalid";

export interface SmartValueTokenPreview {
  token: string;
  path: string;
  status: SmartValueTokenStatus;
  value?: string | null;
}

export interface SmartValuePreviewResponse {
  rendered: string;
  run_id?: string | null;
  tokens: SmartValueTokenPreview[];
}

export interface CreateAutomationEdgeRequest {
  edge_id?: string | null;
  source_node_id: string;
  target_node_id: string;
  label?: AutomationEdgeLabel;
  condition?: string | null;
}

export interface CreateAutomationTriggerRequest {
  trigger_id?: string | null;
  type: AutomationTriggerType;
  name: string;
  enabled?: boolean;
  entry_node_id: string;
  config?: Record<string, unknown>;
}

export interface UpdateAutomationTriggerRequest {
  type?: AutomationTriggerType;
  name?: string;
  enabled?: boolean;
  entry_node_id?: string;
  config?: Record<string, unknown>;
}

export interface SaveAutomationGraphRequest {
  nodes: CreateAutomationNodeRequest[];
  edges: CreateAutomationEdgeRequest[];
  triggers?: CreateAutomationTriggerRequest[];
}

export interface StartAutomationRunRequest {
  trigger_id?: string | null;
  input: Record<string, unknown>;
}

export interface EnableAutomationSkillRequest {
  config: Record<string, unknown>;
}

export interface AutomationRunResponse {
  run_id: string;
  automation_id: string;
  trigger_id?: string | null;
  conversation_id?: string | null;
  status: AutomationRunStatus;
  error?: string | null;
  created_by: string;
  created_at: string;
  started_at?: string | null;
  completed_at?: string | null;
}

export interface AutomationRunNodeResult {
  result_id: string;
  run_id: string;
  automation_id: string;
  node_id: string;
  status: AutomationNodeRunStatus;
  input: Record<string, unknown>;
  output: Record<string, unknown>;
  error?: string | null;
  message_ids: Record<string, string>;
  started_at: string;
  completed_at?: string | null;
  /** Tool calls the step's agent made; when above zero, `getStepEvents` lists them. */
  tool_call_count: number;
}

/** One recorded tool event of a step, as the API keeps it (TOOL_CALL_START or TOOL_CALL_RESULT). */
export interface AutomationStepEvent {
  event_type: string;
  content: string;
  tool_call_id?: string | null;
  tool_name?: string | null;
  tool_args?: Record<string, unknown> | null;
  /** The real tool behind a wrapper such as `call_mcp_tool`, when there is one. */
  display_tool_name?: string | null;
  display_tool_args?: Record<string, unknown> | null;
  success?: boolean | null;
  /** On a result: when the tool itself ran. Absent on runs recorded before timings were kept. */
  started_at?: string | null;
  completed_at?: string | null;
}

export interface AutomationStepEventsResponse {
  events: AutomationStepEvent[];
}

export interface AutomationRunDetailResponse {
  run: AutomationRunResponse;
  context: Record<string, unknown>;
  node_results: AutomationRunNodeResult[];
}

export interface PaginatedResponse<T> {
  items: T[];
  next_cursor?: string | null;
  has_more: boolean;
}

/** How many of an automation's runs retention has removed: in the last `days`, and ever. */
export interface PurgedRunCount {
  days: number;
  removed: number;
  removed_total: number;
}

/** How long the account keeps automation runs. Off unless an admin turns it on. */
export interface RunRetentionSettings {
  enabled: boolean;
  retention_days: number;
}
