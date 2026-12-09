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
app.use(express.json({ limit: "25mb" }));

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

app.post("/sessions", requireAuth, (req, res) => {
  const {
    prompt,
    systemPrompt = "",
    provider,
    apiKey,
    model,
    baseURL,
    githubToken,
    driveToken
  } = req.body as {
    prompt?: string;
    systemPrompt?: string;
    provider?: ProviderConfig["provider"];
    apiKey?: string;
    model?: string;
    baseURL?: string;
    githubToken?: string;
    driveToken?: string;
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

  const providerConfig: ProviderConfig = { provider, apiKey: apiKey.trim(), model: model.trim(), baseURL };
  const credentials: RunnerCredentials = { githubToken, driveToken };

  void runAgentLoop(session, prompt.trim(), systemPrompt, providerConfig, credentials);

  res.status(201).json({ sessionId, workspace: workspace.rootDir });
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
