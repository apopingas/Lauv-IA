import "dotenv/config";
import crypto from "node:crypto";
import express from "express";
import cors from "cors";
import { SessionWorkspace } from "./sandbox/workspace.js";
import { AgentEvent, AgentSession, runAgentLoop } from "./agent/loop.js";
import { ProviderConfig } from "./providers/router.js";
import { RunnerCredentials } from "./agent/tools.js";

const app = express();
app.use(cors());
app.use(express.json({ limit: "32mb" }));

const PORT = Number(process.env.PORT || 8787);
const RUNNER_TOKEN = (process.env.RUNNER_TOKEN || "").trim();

const sessions = new Map<string, AgentSession>();

function requireAuth(req: express.Request, res: express.Response, next: express.NextFunction): void {
  if (!RUNNER_TOKEN) {
    next();
    return;
  }
  const auth = req.headers.authorization || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (token !== RUNNER_TOKEN) {
    res.status(401).json({ error: "Runner token inválido." });
    return;
  }
  next();
}

app.get("/health", (_req, res) => {
  res.json({ ok: true, service: "lauv-agent-runner", active_sessions: sessions.size });
});

type HistoryItem = { role: "user" | "assistant"; content: string };

app.post("/sessions", requireAuth, (req, res) => {
  const {
    prompt,
    systemPrompt = "",
    provider,
    apiKey,
    model,
    baseURL,
    githubToken,
    driveToken,
    history,
    files,
    binaries
  } = req.body as {
    prompt?: string;
    systemPrompt?: string;
    provider?: ProviderConfig["provider"];
    apiKey?: string;
    model?: string;
    baseURL?: string;
    githubToken?: string;
    driveToken?: string;
    /** Historial reciente del chat (últimos mensajes), para no empezar ciego. */
    history?: HistoryItem[];
    /** Archivos del workspace local del iPhone a materializar en el sandbox {path, content}. */
    files?: Array<{ path: string; content: string }>;
    /** Binarios del workspace local (p. ej. .zip en base64) que el texto no puede representar. */
    binaries?: Array<{ path: string; base64: string }>;
  };

  if (!prompt?.trim() || !provider || !apiKey?.trim() || !model?.trim()) {
    res.status(400).json({ error: "Faltan prompt, provider, apiKey o model." });
    return;
  }

  const sessionId = crypto.randomUUID().slice(0, 12);
  const workspace = new SessionWorkspace(sessionId);
  const session: AgentSession = {
    id: sessionId,
    workspace,
    abortController: new AbortController(),
    queuedMessages: [],
    listeners: new Set(),
    historyEvents: [],
    finished: false
  };
  sessions.set(sessionId, session);

  // Sembrar el workspace con los archivos del iPhone (si vienen) antes de arrancar el loop.
  if (Array.isArray(files)) {
    for (const f of files.slice(0, 200)) {
      if (f?.path && typeof f.content === "string") {
        try { workspace.writeFile(f.path, f.content); } catch { /* ruta inválida: se ignora */ }
      }
    }
  }
  // Binarios (.zip): se escriben tal cual y se descomprimen automáticamente.
  const binaryNote = ingestBinaries(workspace, binaries);
  (session as unknown as { initialNote?: string }).initialNote = binaryNote;
  if (Array.isArray(history) && history.length > 0) {
    const seeded = history
      .filter((h) => (h.role === "user" || h.role === "assistant") && typeof h.content === "string" && h.content.trim())
      .slice(-20)
      .map((h) => ({ role: h.role, content: h.content.slice(0, 8000) }));
    (session as unknown as { initialHistory?: unknown[] }).initialHistory = seeded;
  }

  const providerConfig: ProviderConfig = { provider, apiKey: apiKey.trim(), model: model.trim(), baseURL };
  const credentials: RunnerCredentials = { githubToken, driveToken };

  const effectivePrompt = binaryNote ? `${prompt.trim()}\n\n${binaryNote}` : prompt.trim();
  void runAgentLoop(session, effectivePrompt, systemPrompt, providerConfig, credentials);

  res.status(201).json({ sessionId, workspace: workspace.rootDir });
});

/** Materializa binarios (p. ej. .zip) subidos desde iOS y devuelve la nota para el prompt. */
function ingestBinaries(
  workspace: SessionWorkspace,
  binaries?: Array<{ path: string; base64: string }>
): string {
  if (!Array.isArray(binaries) || binaries.length === 0) return "";
  const notes: string[] = [];
  for (const b of binaries.slice(0, 10)) {
    if (!b?.path || typeof b.base64 !== "string" || !b.base64) continue;
    try {
      workspace.writeBinaryBase64(b.path, b.base64);
      if (/\.zip$/i.test(b.path)) {
        try {
          const names = workspace.zipEntryNames(b.path);
          const dest = (b.path.replace(/\.zip$/i, "") || "extraido");
          const res = workspace.extractZip(b.path, dest);
          notes.push(
            `El usuario adjuntó el ZIP «${b.path}» (ya está en el workspace y descomprimido en «${dest}/»). ` +
            `Escribe en el prompt: "descomprime ${b.path} y revisa sus archivos". ` +
            `Contiene ${names.length} entrada(s): ${names.slice(0, 80).join(", ")}${names.length > 80 ? "…" : ""}. ` +
            `Extracción: ${JSON.stringify(res).slice(0, 500)} ` +
            `Usa list_files/read_file/search_files para inspeccionarlo y editarlo; no lo vuelvas a descomprimir salvo que haga falta.`
          );
        } catch (e) {
          notes.push(`El ZIP «${b.path}» llegó al workspace pero no se pudo descomprimir automáticamente (${(e as Error).message}). Usa extract_zip para reintentarlo.`);
        }
      } else {
        notes.push(`El archivo binario «${b.path}» ya está en el workspace del servidor.`);
      }
    } catch {
      /* ruta inválida: se ignora */
    }
  }
  return notes.join("\n\n");
}

/**
 * Continúa una sesión existente con un nuevo mensaje, reusando el MISMO workspace
 * y el historial completo del agente (como un chat real, no una sesión ciega nueva).
 * Body: { prompt, provider?, apiKey?, model?, baseURL?, githubToken?, driveToken?, binaries? }
 * Si no vienen credenciales se reutilizan las de la sesión original.
 */
app.post("/sessions/:id/message", requireAuth, (req, res) => {
  const session = sessions.get(String(req.params.id));
  if (!session) {
    res.status(404).json({ error: "Sesión no encontrada." });
    return;
  }
  const body = req.body as {
    prompt?: string; systemPrompt?: string;
    provider?: ProviderConfig["provider"]; apiKey?: string; model?: string; baseURL?: string;
    githubToken?: string; driveToken?: string;
    binaries?: Array<{ path: string; base64: string }>;
  };
  if (!body.prompt?.trim()) {
    res.status(400).json({ error: "Falta prompt." });
    return;
  }
  const providerConfig: ProviderConfig = body.provider && body.apiKey && body.model
    ? { provider: body.provider, apiKey: body.apiKey.trim(), model: body.model.trim(), baseURL: body.baseURL }
    : session.providerConfig ?? { provider: "groq", apiKey: "", model: "" };
  if (!providerConfig.apiKey) {
    res.status(400).json({ error: "Faltan credenciales del proveedor para continuar la sesión." });
    return;
  }
  const credentials: RunnerCredentials = {
    githubToken: body.githubToken ?? session.credentials?.githubToken,
    driveToken: body.driveToken ?? session.credentials?.driveToken
  };
  // Binarios adjuntos en ESTE mensaje (.zip): se-ingieren antes de correr y se avisa al agente.
  const binaryNote = ingestBinaries(session.workspace, body.binaries);
  const effectivePrompt = binaryNote ? `${body.prompt.trim()}\n\n${binaryNote}` : body.prompt.trim();
  // Nueva corrida sobre la misma sesión: limpia listeners y marca no-terminada.
  session.abortController = new AbortController();
  session.historyEvents = [];
  session.finished = false;
  void runAgentLoop(session, effectivePrompt, body.systemPrompt ?? "", providerConfig, credentials);
  res.json({ ok: true, sessionId: session.id });
});

app.get("/sessions/:id/stream", requireAuth, (req, res) => {
  const session = sessions.get(String(req.params.id));
  if (!session) {
    res.status(404).json({ error: "Sesión no encontrada." });
    return;
  }

  res.setHeader("Content-Type", "text/event-stream");
  res.setHeader("Cache-Control", "no-cache");
  res.setHeader("Connection", "keep-alive");
  res.flushHeaders?.();

  const send = (event: AgentEvent) => {
    res.write(`event: ${event.type}\n`);
    res.write(`data: ${JSON.stringify(event.data)}\n\n`);
    if (event.type === "done" || event.type === "error") {
      res.end();
    }
  };

  for (const past of session.historyEvents) {
    send(past);
  }

  if (session.finished) {
    res.end();
    return;
  }

  session.listeners.add(send);
  req.on("close", () => {
    session.listeners.delete(send);
  });
});

app.post("/sessions/:id/queue", requireAuth, (req, res) => {
  const session = sessions.get(String(req.params.id));
  if (!session) {
    res.status(404).json({ error: "Sesión no encontrada." });
    return;
  }
  const text = String((req.body as { text?: string })?.text ?? "").trim();
  if (!text) {
    res.status(400).json({ error: "Mensaje vacío." });
    return;
  }
  session.queuedMessages.push(text);
  res.json({ ok: true, queued_count: session.queuedMessages.length });
});

app.post("/sessions/:id/stop", requireAuth, (req, res) => {
  const session = sessions.get(String(req.params.id));
  if (!session) {
    res.status(404).json({ error: "Sesión no encontrada." });
    return;
  }
  session.abortController.abort();
  res.json({ ok: true });
});

app.listen(PORT, () => {
  console.log(`Lauv Agent Runner escuchando en :${PORT}`);
});
