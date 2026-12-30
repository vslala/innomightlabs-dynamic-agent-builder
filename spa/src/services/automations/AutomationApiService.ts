import { httpClient } from "../http/client";
import type {
  AutomationGraphResponse,
  AutomationActionCatalogResponse,
  AutomationNode,
  AutomationResponse,
  AutomationSkillResponse,
  AutomationRunDetailResponse,
  AutomationStepEventsResponse,
  AutomationRunResponse,
  CreateAutomationRequest,
  CreateAutomationTriggerRequest,
  EnableAutomationSkillRequest,
  PaginatedResponse,
  PurgedRunCount,
  RunRetentionSettings,
  SaveAutomationGraphRequest,
  SmartValuePreviewRequest,
  SmartValuePreviewResponse,
  StartAutomationRunRequest,
  AutomationTrigger,
  AutomationTriggerType,
  UpdateAutomationNodeRequest,
  UpdateAutomationRequest,
  UpdateAutomationTriggerRequest,
} from "../../types/automation";
import type { StepConsentState } from "../../types/consent";
import type { FormSchema } from "../../types/form";

class AutomationApiService {
  async getRunRetention(): Promise<RunRetentionSettings> {
    return httpClient.get<RunRetentionSettings>("/automations/settings/run-retention");
  }

  async getRunRetentionForm(): Promise<FormSchema> {
    return httpClient.get<FormSchema>("/automations/settings/run-retention/form");
  }

  async saveRunRetention(data: RunRetentionSettings): Promise<RunRetentionSettings> {
    return httpClient.put<RunRetentionSettings>("/automations/settings/run-retention", data);
  }

  async listAutomations(): Promise<AutomationResponse[]> {
    return httpClient.get<AutomationResponse[]>("/automations");
  }

  async createAutomation(data: CreateAutomationRequest): Promise<AutomationGraphResponse> {
    return httpClient.post<AutomationGraphResponse>("/automations", data);
  }

  async getAutomation(automationId: string): Promise<AutomationResponse> {
    return httpClient.get<AutomationResponse>(`/automations/${automationId}`);
  }

  async updateAutomation(
    automationId: string,
    data: UpdateAutomationRequest
  ): Promise<AutomationResponse> {
    return httpClient.patch<AutomationResponse>(`/automations/${automationId}`, data);
  }

  async deleteAutomation(automationId: string): Promise<void> {
    await httpClient.delete(`/automations/${automationId}`);
  }

  async getGraph(automationId: string): Promise<AutomationGraphResponse> {
    return httpClient.get<AutomationGraphResponse>(`/automations/${automationId}/graph`);
  }

  async getActionCatalog(automationId: string): Promise<AutomationActionCatalogResponse> {
    return httpClient.get<AutomationActionCatalogResponse>(`/automations/${automationId}/action-catalog`);
  }

  /** The steps that act for the owner, what each does, and whether it is approved as it is now. */
  async listStepConsents(automationId: string): Promise<StepConsentState[]> {
    return httpClient.get<StepConsentState[]>(`/automations/${automationId}/consents`);
  }

  /** Approve a step exactly as the owner saw it (`fingerprint`); 409 when it changed since. */
  async approveStep(
    automationId: string,
    nodeId: string,
    body: { fingerprint: string; granted_actions?: string[] }
  ): Promise<StepConsentState> {
    return httpClient.put<StepConsentState>(`/automations/${automationId}/nodes/${nodeId}/consent`, body);
  }

  async revokeStep(automationId: string, nodeId: string): Promise<void> {
    await httpClient.delete(`/automations/${automationId}/nodes/${nodeId}/consent`);
  }

  async listSkills(automationId: string): Promise<AutomationSkillResponse[]> {
    return httpClient.get<AutomationSkillResponse[]>(`/automations/${automationId}/skills`);
  }

  async enableSkill(
    automationId: string,
    skillId: string,
    data: EnableAutomationSkillRequest
  ): Promise<AutomationSkillResponse> {
    return httpClient.post<AutomationSkillResponse>(
      `/automations/${automationId}/skills?skill_id=${encodeURIComponent(skillId)}`,
      data
    );
  }

  async saveGraph(
    automationId: string,
    data: SaveAutomationGraphRequest
  ): Promise<AutomationGraphResponse> {
    return httpClient.put<AutomationGraphResponse>(`/automations/${automationId}/graph`, data);
  }

  async updateNode(
    automationId: string,
    nodeId: string,
    data: UpdateAutomationNodeRequest
  ): Promise<AutomationNode> {
    return httpClient.patch<AutomationNode>(
      `/automations/${automationId}/nodes/${nodeId}`,
      data
    );
  }

  async previewSmartValues(
    automationId: string,
    data: SmartValuePreviewRequest
  ): Promise<SmartValuePreviewResponse> {
    return httpClient.post<SmartValuePreviewResponse>(
      `/automations/${automationId}/smart-values/preview`,
      data
    );
  }

  async listTriggers(automationId: string): Promise<AutomationTrigger[]> {
    return httpClient.get<AutomationTrigger[]>(`/automations/${automationId}/triggers`);
  }

  async getTriggerForm(
    automationId: string,
    triggerType: AutomationTriggerType
  ): Promise<FormSchema> {
    return httpClient.get<FormSchema>(
      `/automations/${automationId}/triggers/forms/${triggerType}`
    );
  }

  async createTrigger(
    automationId: string,
    data: CreateAutomationTriggerRequest
  ): Promise<AutomationTrigger> {
    return httpClient.post<AutomationTrigger>(`/automations/${automationId}/triggers`, data);
  }

  async updateTrigger(
    automationId: string,
    triggerId: string,
    data: UpdateAutomationTriggerRequest
  ): Promise<AutomationTrigger> {
    return httpClient.patch<AutomationTrigger>(
      `/automations/${automationId}/triggers/${triggerId}`,
      data
    );
  }

  async deleteTrigger(automationId: string, triggerId: string): Promise<void> {
    await httpClient.delete(`/automations/${automationId}/triggers/${triggerId}`);
  }

  async testRun(
    automationId: string,
    data: StartAutomationRunRequest
  ): Promise<AutomationRunResponse> {
    return httpClient.post<AutomationRunResponse>(`/automations/${automationId}/test-run`, data);
  }

  async listRuns(
    automationId: string,
    limit: number = 20,
    cursor?: string | null
  ): Promise<PaginatedResponse<AutomationRunResponse>> {
    const params = new URLSearchParams();
    params.append("limit", limit.toString());
    if (cursor) {
      params.append("cursor", cursor);
    }
    return httpClient.get<PaginatedResponse<AutomationRunResponse>>(
      `/automations/${automationId}/runs?${params.toString()}`
    );
  }

  async countPurgedRuns(automationId: string, days: number = 30): Promise<PurgedRunCount> {
    return httpClient.get<PurgedRunCount>(`/automations/${automationId}/purged-runs?days=${days}`);
  }

  async getRun(
    automationId: string,
    runId: string
  ): Promise<AutomationRunDetailResponse> {
    return httpClient.get<AutomationRunDetailResponse>(
      `/automations/${automationId}/runs/${runId}`
    );
  }

  /** Every tool call and result of one step, whole and in order. Loaded on demand: run polling stays light. */
  async getStepEvents(
    automationId: string,
    runId: string,
    resultId: string
  ): Promise<AutomationStepEventsResponse> {
    return httpClient.get<AutomationStepEventsResponse>(
      `/automations/${automationId}/runs/${runId}/results/${resultId}/events`
    );
  }
}

export const automationApiService = new AutomationApiService();
