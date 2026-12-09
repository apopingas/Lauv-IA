import { SessionWorkspace } from "../sandbox/workspace.js";
import { callProviderWithTools, ProviderConfig, UnifiedMessage } from "../providers/router.js";
import { AGENT_TOOLS, executeToolCall, previewToolStep, RunnerCredentials } from "./tools.js";

export interface AgentEvent {
  type: "status" | "step_start" | "step_done" | "thinking" | "text" | "queued_applied" | "done" | "error";
  data: Record<string, unknown>;
}

export interface AgentSession {
  id: string;
  workspace: SessionWorkspace;
  abortController: AbortController;
  queuedMessages: string[];
  listeners: Set<(event: AgentEvent) => void>;
  historyEvents: AgentEvent[];
  finished: boolean;
}

export function emitEvent(session: AgentSession, event: AgentEvent): void {
  session.historyEvents.push(event);
  for (const listener of session.listeners) {
    listener(event);
  }
}

export async function runAgentLoop(
  session: AgentSession,
  prompt: string,
  systemPrompt: string,
  providerConfig: ProviderConfig,
  credentials: RunnerCredentials,
  maxIterations = Number(process.env.MAX_AGENT_ITERATIONS || 20)
): Promise<void> {
  const defaultSystem = [
    systemPrompt,
    "Eres un agente autónomo con acceso a un workspace aislado por sesión, terminal bash, archivos, GitHub y Google Drive.",
    "Reglas de trabajo:",
    "1. Empieza revisando el workspace si hace falta (`workspace_info` / `list_files`).",
    "2. Lee archivos por rangos de líneas (`read_file`) sin saturar el contexto.",
    "3. Después de editar o parchear un archivo (`write_file` / `patch_file`), verifica siempre el resultado (leyendo el cambio o corriendo pruebas/compilación con `run_command`).",
    "4. Explica brevemente cada avance mientras ejecutas tus herramientas."
  ]
    .filter(Boolean)
    .join("\n");

  const messages: UnifiedMessage[] = [
    { role: "system", content: defaultSystem },
    { role: "user", content: prompt }
  ];

  emitEvent(session, { type: "status", data: { state: "running", message: "Iniciando agente…" } });

  try {
    for (let iter = 0; iter < maxIterations; iter++) {
      if (session.abortController.signal.aborted) {
        emitEvent(session, { type: "status", data: { state: "stopped", message: "Ejecución detenida por el usuario." } });
        break;
      }

      // Inyecta mensajes en cola enviados desde iOS mientras el agente trabajaba.
      if (session.queuedMessages.length > 0) {
        const extra = session.queuedMessages.splice(0, session.queuedMessages.length);
        const combined = extra.join("\n\n");
        messages.push({ role: "user", content: `[Instrucción adicional en cola]:\n${combined}` });
        emitEvent(session, { type: "queued_applied", data: { text: combined } });
      }

      const turn = await callProviderWithTools(
        providerConfig,
        messages,
        AGENT_TOOLS,
        session.abortController.signal
      );

      if (turn.thinking) {
        emitEvent(session, { type: "thinking", data: { text: turn.thinking } });
      }

      if (turn.text.trim()) {
        emitEvent(session, { type: "text", data: { text: turn.text } });
      }

      if (turn.toolCalls.length === 0) {
        emitEvent(session, { type: "done", data: { iterations: iter + 1 } });
        session.finished = true;
        return;
      }

      messages.push({
        role: "assistant",
        content: turn.text,
        toolCalls: turn.toolCalls
      });

      let editedAnyFile = false;
      for (const call of turn.toolCalls) {
        if (session.abortController.signal.aborted) break;

        const stepId = `${iter}_${call.id}`;
        const preview = previewToolStep(call.name, call.arguments);
        emitEvent(session, {
          type: "step_start",
          data: {
            id: stepId,
            kind: preview.stepKind,
            title: preview.title,
            command: preview.command
          }
        });

        const outcome = await executeToolCall(call.name, call.arguments, session.workspace, credentials);
        if (outcome.editedFilePath) editedAnyFile = true;

        emitEvent(session, {
          type: "step_done",
          data: {
            id: stepId,
            kind: outcome.stepKind,
            title: outcome.title,
            command: outcome.command,
            exitCode: outcome.exitCode,
            detail: outcome.detail
          }
        });

        messages.push({
          role: "tool",
          toolCallId: call.id,
          toolName: call.name,
          content: outcome.output
        });
      }

      if (editedAnyFile) {
        messages.push({
          role: "user",
          content: "[Recordatorio del sistema]: Editaste archivos. Verifica tus cambios (por ejemplo con `run_command` o `read_file`) antes de concluir."
        });
      }
    }

    if (!session.finished) {
      emitEvent(session, {
        type: "text",
        data: { text: "\n\nSe alcanzó el límite máximo de iteraciones del agente." }
      });
      emitEvent(session, { type: "done", data: { iterations: maxIterations } });
    }
  } catch (err) {
    if (session.abortController.signal.aborted) {
      emitEvent(session, { type: "status", data: { state: "stopped", message: "Cancelado." } });
    } else {
      const msg = err instanceof Error ? err.message : String(err);
      emitEvent(session, { type: "error", data: { message: msg } });
    }
  } finally {
    session.finished = true;
  }
}
