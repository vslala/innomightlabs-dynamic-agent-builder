/**
 * Chat Service - handles SSE streaming for agent conversations.
 */

import type { ConsentDecision, ConsentRequest } from "../../types/consent";
import type {
  GenerateImageRequest,
  GenerateImageResponse,
  OutgoingMessage,
  SendMessageRequest,
  SSEEvent,
} from "../../types/message";
import { chatPath } from "../builder/ila";
import { authorizedFetch } from "../http";

const TURN_ID_HEADER = "X-Turn-Id";
const FOLLOW_TURN_MAX_ATTEMPTS = 3;
const FOLLOW_TURN_RETRY_DELAY_MS = 500;

/** An error's `detail` is a string, or `{code, message}` when the API refused something like an image. */
function detailMessage(detail: unknown): string | undefined {
  if (typeof detail === "string") return detail;
  if (detail && typeof detail === "object" && "message" in detail && typeof detail.message === "string") {
    return detail.message;
  }
  return undefined;
}

export type SSEEventHandler = (event: SSEEvent) => void;

export interface ChatStreamOptions {
  onEvent: SSEEventHandler;
  onError?: (error: Error) => void;
  onComplete?: () => void;
  /** Fired once the response headers arrive, before any SSE event. */
  onTurnStarted?: (turnId: string) => void;
  /** A turn is already running for this conversation; attach to it instead of erroring. */
  onConflict?: (turnId: string) => void;
  /** Aborts reading the stream. Never aborts the server-side turn itself. */
  signal?: AbortSignal;
}

/** A chat turn still running (or just finished) server-side, for reattaching after navigation. */
export interface ActiveTurn {
  turn_id: string;
  conversation_id: string;
  agent_id: string;
  status: "running" | "succeeded" | "failed" | "cancelled";
  created_at: string;
}

class ChatService {
  private baseUrl: string;

  constructor() {
    this.baseUrl = import.meta.env.VITE_API_BASE_URL || "http://localhost:8000";
  }

  async generateImage(
    agentId: string,
    conversationId: string,
    request: GenerateImageRequest
  ): Promise<GenerateImageResponse> {
    const url = `${this.baseUrl}/agents/${agentId}/${conversationId}/generate-image`;

    const response = await authorizedFetch(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
      },
      body: JSON.stringify(request),
    });

    if (!response.ok) {
      const errorData = await response.json().catch(() => ({}));
      throw new Error(errorData.detail || `HTTP ${response.status}`);
    }

    return response.json();
  }

  async generateImageStream(
    agentId: string,
    conversationId: string,
    request: GenerateImageRequest,
    options: ChatStreamOptions
  ): Promise<void> {
    const { onEvent, onError, onComplete, signal } = options;

    const url = `${this.baseUrl}/agents/${agentId}/${conversationId}/generate-image-stream`;

    try {
      const response = await authorizedFetch(url, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
        },
        body: JSON.stringify(request),
        signal,
      });

      if (!response.ok) {
        const errorData = await response.json().catch(() => ({}));
        throw new Error(errorData.detail || `HTTP ${response.status}`);
      }

      if (!response.body) {
        throw new Error("No response body");
      }

      await this.readSSEStream(response.body, onEvent);
      onComplete?.();
    } catch (error) {
      if (error instanceof Error && error.name === "AbortError") {
        return;
      }
      onError?.(error instanceof Error ? error : new Error(String(error)));
    }
  }

  /**
   * Send a message to an agent and stream the response via SSE.
   *
   * The turn keeps running server-side even if `options.signal` later aborts
   * this read — see api/docs/LLD-async-chat-turns.md. The response carries an
   * `X-Turn-Id` header (delivered via `onTurnStarted`); a caller that wants to
   * reattach after navigating away or refreshing uses `followTurn` with that id
   * instead of resending the message.
   *
   * @param agentId - The agent to send the message to
   * @param conversationId - The conversation context
   * @param message - The text, and what goes with it (uploaded images and documents)
   * @param options - Stream event handlers
   */
  async sendMessage(
    agentId: string,
    conversationId: string,
    message: OutgoingMessage,
    options: ChatStreamOptions
  ): Promise<void> {
    await this.streamTurn(agentId, conversationId, "/send-message", sendMessageBody(message), options);
  }

  /** Every consent card in the conversation, and where each stands: what the chat shows after a reload. */
  async listConsents(agentId: string, conversationId: string): Promise<ConsentRequest[]> {
    const response = await authorizedFetch(`${this.baseUrl}${chatPath(agentId, conversationId)}/consents`);
    if (!response.ok) {
      throw new Error(`HTTP ${response.status}`);
    }
    return (await response.json()) as ConsentRequest[];
  }

  /** Approve (perhaps with edits, or always) or reject a card; the turn that carries on from it streams back. */
  async decideConsent(
    agentId: string,
    conversationId: string,
    consentId: string,
    decision: ConsentDecision,
    options: ChatStreamOptions
  ): Promise<void> {
    const path = `/consents/${encodeURIComponent(consentId)}/decision`;
    await this.streamTurn(agentId, conversationId, path, decision, options);
  }

  /** POST something that starts a turn, then stream that turn's events. */
  private async streamTurn(
    agentId: string,
    conversationId: string,
    path: string,
    body: unknown,
    options: ChatStreamOptions
  ): Promise<void> {
    const { onEvent, onError, onComplete, onTurnStarted, onConflict, signal } = options;
    let turnId: string | null = null;
    let lastSequence = 0;

    try {
      const url = `${this.baseUrl}${chatPath(agentId, conversationId)}${path}`;
      const response = await authorizedFetch(url, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
        },
        body: JSON.stringify(body),
        signal,
      });

      if (response.status === 409) {
        const errorData = await response.json().catch(() => ({}));
        const runningTurnId = errorData.detail?.turn_id;
        if (runningTurnId && onConflict) {
          onConflict(runningTurnId);
          return;
        }
        throw new Error(errorData.detail?.message || "This conversation already has a response in progress.");
      }

      if (!response.ok) {
        const errorData = await response.json().catch(() => ({}));
        throw new Error(detailMessage(errorData.detail) || `HTTP ${response.status}`);
      }

      if (!response.body) {
        throw new Error("No response body");
      }

      turnId = response.headers.get(TURN_ID_HEADER);
      if (turnId) {
        onTurnStarted?.(turnId);
      }

      await this.readSSEStream(response.body, onEvent, (sequence) => (lastSequence = sequence));

      onComplete?.();
    } catch (error) {
      if (error instanceof Error && error.name === "AbortError") {
        // Stream was cancelled, don't treat as error
        return;
      }
      // The connection dropped, not the turn: it is still running server-side, so carry on from where it broke
      if (turnId) {
        await this.followTurn(agentId, conversationId, turnId, options, lastSequence);
        return;
      }
      onError?.(error instanceof Error ? error : new Error(String(error)));
    }
  }

  /** The turn still running for this conversation, if any — for reattaching on mount. */
  async getActiveTurn(agentId: string, conversationId: string): Promise<ActiveTurn | null> {
    const response = await authorizedFetch(`${this.baseUrl}${chatPath(agentId, conversationId)}/turns/active`);

    if (!response.ok) {
      throw new Error(`HTTP ${response.status}`);
    }

    return response.json();
  }

  /**
   * Tail a turn's transcript: replay everything already produced, then follow
   * live. `onComplete` fires both when the turn finishes and when the turn is
   * too old to replay (410 Gone) — in the latter case the caller should simply
   * refetch messages, since the assistant message is already persisted by then.
   */
  async followTurn(
    agentId: string,
    conversationId: string,
    turnId: string,
    options: ChatStreamOptions,
    /** Events up to this one were already delivered. */
    afterSequence = 0
  ): Promise<void> {
    const { onEvent, onError, onComplete, signal } = options;

    for (let attempt = 1; attempt <= FOLLOW_TURN_MAX_ATTEMPTS; attempt++) {
      const url = `${this.baseUrl}${chatPath(agentId, conversationId)}/turns/${turnId}/events?after_sequence=${afterSequence}`;

      try {
        const response = await authorizedFetch(url, {
          signal,
        });

        if (response.status === 410) {
          onComplete?.();
          return;
        }
        if (!response.ok) {
          const errorData = await response.json().catch(() => ({}));
          throw new Error(errorData.detail || `HTTP ${response.status}`);
        }
        if (!response.body) {
          throw new Error("No response body");
        }

        // Tracked per event, so a retry resumes after what arrived instead of replaying it onto the page again
        await this.readSSEStream(response.body, onEvent, (sequence) => (afterSequence = sequence));
        onComplete?.();
        return;
      } catch (error) {
        if (error instanceof Error && error.name === "AbortError") {
          return;
        }
        if (attempt === FOLLOW_TURN_MAX_ATTEMPTS) {
          onError?.(error instanceof Error ? error : new Error(String(error)));
          return;
        }
        await sleep(FOLLOW_TURN_RETRY_DELAY_MS * attempt);
      }
    }
  }

  /** Stop an in-progress turn. A 404 means it already finished — not an error. */
  async stopTurn(agentId: string, conversationId: string, turnId: string): Promise<void> {
    const response = await authorizedFetch(
      `${this.baseUrl}${chatPath(agentId, conversationId)}/turns/${turnId}/stop`,
      {
        method: "POST",
      }
    );

    if (!response.ok && response.status !== 404) {
      throw new Error(`HTTP ${response.status}`);
    }
  }

  /** Reads one SSE response body, dispatching each event and reporting its `id:` sequence once handled. */
  private async readSSEStream(
    body: ReadableStream<Uint8Array>,
    onEvent: SSEEventHandler,
    onSequence?: (sequence: number) => void
  ): Promise<void> {
    const reader = body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";

    const consumeBlock = (block: string) => {
      let sequence = 0;
      for (const line of block.split("\n")) {
        if (line.startsWith("id: ")) {
          sequence = Number(line.slice(4));
        } else if (line.startsWith("data: ")) {
          try {
            const jsonStr = line.slice(6);
            const event: SSEEvent = JSON.parse(jsonStr);
            onEvent(event);
          } catch (e) {
            console.error("Failed to parse SSE event:", e, line);
          }
        }
      }
      if (sequence) onSequence?.(sequence);
    };

    while (true) {
      const { done, value } = await reader.read();

      if (done) {
        break;
      }

      buffer += decoder.decode(value, { stream: true });

      const blocks = buffer.split("\n\n");
      buffer = blocks.pop() || "";

      for (const block of blocks) {
        consumeBlock(block);
      }
    }

    // The stream can end (server closes the connection right after its last
    // write) before the final event's trailing blank-line separator arrives
    // as its own chunk. A well-formed final block is still parseable on its
    // own, so consume whatever is left instead of silently discarding it --
    // this is the one gap that let the turn's last event (often
    // ASSISTANT_MESSAGE_SAVED) vanish from the live view while remaining
    // correctly persisted server-side.
    if (buffer.trim()) {
      consumeBlock(buffer);
    }
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

// Singleton instance
export const chatService = new ChatService();

/** The request body: only the parts the message has, so a server that predates one sees the request it knows. */
export function sendMessageBody({ content, imageIds, references }: OutgoingMessage): SendMessageRequest {
  return {
    content,
    ...(imageIds?.length ? { image_ids: imageIds } : {}),
    ...(references?.length ? { references: references.map(({ kind, id }) => ({ kind, id })) } : {}),
  };
}
