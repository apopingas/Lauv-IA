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
  /** Historial persistente de la conversación (sobrevive entre mensajes del mismo chat). */
  messages?: UnifiedMessage[];
  providerConfig?: ProviderConfig;
  credentials?: RunnerCredentials;
}

/** Tools de solo lectura permitidas para subagentes `explore`. */
const EXPLORE_ALLOWED_TOOLS = new Set([
  "workspace_info", "list_files", "read_file", "search_files",
  "github_clone", "github_status_diff", "gdrive_list"
]);

export interface SubLoopResult {
  summary: string;
  iterations: number;
  editedFiles: string[];
}

/**
 * Subagente aislado: mismo workspace, contexto limpio, sin eventos al cliente principal
 * (solo se notifican start/done para visibilidad). Devuelve un resumen compacto.
 */
export async function runSubLoop(opts: {
  task: string;
  agentType: "explore" | "general";
  workspace: SessionWorkspace;
  credentials: RunnerCredentials;
  providerConfig: ProviderConfig;
  signal?: AbortSignal;
  maxIterations: number;
  depth: number;
  onEvent?: (type: string, data: Record<string, unknown>) => void;
}): Promise<SubLoopResult> {
  const { callProviderWithTools } = await import("../providers/router.js");
  const { AGENT_TOOLS: ALL_TOOLS, executeToolCall: exec } = await import("./tools.js");
  const tools = opts.agentType === "explore"
    ? ALL_TOOLS.filter((t) => EXPLORE_ALLOWED_TOOLS.has(t.name))
    : ALL_TOOLS.filter((t) => t.name !== "spawn_subagent");
  const system = opts.agentType === "explore"
    ? "Eres un subagente de exploración (solo lectura). Explora con list_files/search_files/read_file y devuelve un resumen factual y breve. No edites ni ejecutes comandos."
    : "Eres un subagente que ejecuta una subtarea acotada en el workspace. Trabaja hasta terminar, verifica tus cambios y devuelve un resumen breve de qué hiciste.";
  const messages: UnifiedMessage[] = [
    { role: "system", content: system },
    { role: "user", content: opts.task }
  ];
  const editedFiles: string[] = [];
  let lastText = "";
  let iterations = 0;
  for (let iter = 0; iter < opts.maxIterations; iter++) {
    if (opts.signal?.aborted) break;
    iterations = iter + 1;
    const turn = await callProviderWithTools(opts.providerConfig, messages, tools, opts.signal);
    if (turn.text.trim()) lastText = turn.text;
    if (turn.toolCalls.length === 0) break;
    messages.push({ role: "assistant", content: turn.text, toolCalls: turn.toolCalls });
    for (const call of turn.toolCalls) {
      const outcome = await exec(call.name, call.arguments, opts.workspace, opts.credentials, {
        providerConfig: opts.providerConfig, signal: opts.signal, depth: opts.depth
      });
      if (outcome.editedFilePath) editedFiles.push(outcome.editedFilePath);
      messages.push({ role: "tool", toolCallId: call.id, toolName: call.name, content: outcome.output });
    }
  }
  return { summary: lastText || "(sin resumen)", iterations, editedFiles };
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
    "4. Explica brevemente cada avance mientras ejecutas tus herramientas.",
    "5. Busca con `search_files` antes de leer archivos enteros. Para subtareas de exploración o verificación independientes, puedes delegar con `spawn_subagent` (tipo 'explore' = solo lectura) y seguir con el resultado resumido."
  ]
    .filter(Boolean)
    .join("\n");

  // Si la sesión persiste (mismo chat), reutiliza el historial anterior en vez de empezar de cero.
  const messages: UnifiedMessage[] = session.messages && session.messages.length > 0
    ? session.messages
    : [
        { role: "system", content: defaultSystem },
        ...((session as unknown as { initialHistory?: UnifiedMessage[] }).initialHistory ?? [])
      ];
  session.messages = messages;
  session.providerConfig = providerConfig;
  session.credentials = credentials;
  // La primera vez el system va primero; en mensajes siguientes solo se añade el nuevo prompt.
  if (messages[0]?.role !== "system") messages.unshift({ role: "system", content: defaultSystem });
  // Nota inicial (p. ej. ZIP subido y descomprimido al crear la sesión): solo la primera vez.
  const initialNote = (session as unknown as { initialNote?: string }).initialNote;
  if (initialNote && !session.historyEvents.length) {
    messages.push({ role: "user", content: initialNote });
    (session as unknown as { initialNote?: string }).initialNote = undefined;
  }
  messages.push({ role: "user", content: prompt });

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

      if (turn.toolCalls.length === 0) {
        // Sin tools: este texto SÍ es la respuesta final.
        if (turn.text.trim()) {
          emitEvent(session, { type: "text", data: { text: turn.text } });
        }
        emitEvent(session, { type: "done", data: { iterations: iter + 1 } });
        session.finished = true;
        return;
      }
      // Con tools: el texto de esta ronda es NARRATIVA (va en step_start), no respuesta final.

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
        // Texto intermedio del modelo en esta ronda: va como 'narrative' del paso,
        // para que la app lo muestre en el timeline y NO se mezcle con la respuesta final.
        const narrative = turn.text.trim() || undefined;
        emitEvent(session, {
          type: "step_start",
          data: {
            id: stepId,
            kind: preview.stepKind,
            title: preview.title,
            command: preview.command,
            narrative
          }
        });

        const startedMs = Date.now();
        const outcome = await executeToolCall(call.name, call.arguments, session.workspace, credentials, {
          providerConfig,
          signal: session.abortController.signal,
          depth: 0,
          onEvent: (type, data) => emitEvent(session, { type: type as AgentEvent["type"], data })
        });
        const durationMs = Math.max(1, Date.now() - startedMs);
        if (outcome.editedFilePath) editedAnyFile = true;

        emitEvent(session, {
          type: "step_done",
          data: {
            id: stepId,
            kind: outcome.stepKind,
            title: outcome.title,
            command: outcome.command,
            exitCode: outcome.exitCode,
            detail: outcome.detail,
            duration_ms: durationMs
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
