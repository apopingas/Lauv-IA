import { ToolDefinition } from "../agent/tools.js";

export type ProviderKind = "openai" | "anthropic" | "gemini" | "nvidia" | "groq";

export interface ProviderConfig {
  provider: ProviderKind;
  apiKey: string;
  model: string;
  baseURL?: string;
}

export interface UnifiedMessage {
  role: "system" | "user" | "assistant" | "tool";
  content: string;
  toolCallId?: string;
  toolName?: string;
  toolCalls?: UnifiedToolCall[];
}

export interface UnifiedToolCall {
  id: string;
  name: string;
  arguments: Record<string, unknown>;
  thoughtSignature?: string;
}

export interface ModelTurnResult {
  text: string;
  thinking?: string;
  toolCalls: UnifiedToolCall[];
}

export async function callProviderWithTools(
  config: ProviderConfig,
  messages: UnifiedMessage[],
  tools: ToolDefinition[],
  signal?: AbortSignal
): Promise<ModelTurnResult> {
  switch (config.provider) {
    case "anthropic":
      return callAnthropic(config, messages, tools, signal);
    case "gemini":
      return callGemini(config, messages, tools, signal);
    case "openai":
    case "nvidia":
    case "groq":
      return callOpenAICompatible(config, messages, tools, signal);
  }
}

async function callOpenAICompatible(
  config: ProviderConfig,
  messages: UnifiedMessage[],
  tools: ToolDefinition[],
  signal?: AbortSignal
): Promise<ModelTurnResult> {
  const endpoint =
    config.baseURL ||
    (config.provider === "nvidia"
      ? "https://integrate.api.nvidia.com/v1/chat/completions"
      : config.provider === "groq"
      ? "https://api.groq.com/openai/v1/chat/completions"
      : "https://api.openai.com/v1/chat/completions");

  const formattedMessages = messages.map((m) => {
    if (m.role === "tool") {
      return {
        role: "tool",
        tool_call_id: m.toolCallId,
        content: m.content
      };
    }
    if (m.role === "assistant" && m.toolCalls?.length) {
      return {
        role: "assistant",
        content: m.content || null,
        tool_calls: m.toolCalls.map((tc) => ({
          id: tc.id,
          type: "function",
          function: {
            name: tc.name,
            arguments: JSON.stringify(tc.arguments)
          }
        }))
      };
    }
    return { role: m.role, content: m.content };
  });

  const openAITools = tools.map((t) => ({
    type: "function",
    function: {
      name: t.name,
      description: t.description,
      parameters: t.parameters
    }
  }));

  const res = await fetch(endpoint, {
    method: "POST",
    signal,
    headers: {
      Authorization: `Bearer ${config.apiKey}`,
      "Content-Type": "application/json"
    },
    body: JSON.stringify({
      model: config.model,
      messages: formattedMessages,
      tools: openAITools,
      temperature: 0.4
    })
  });

  const json = (await res.json()) as Record<string, unknown>;
  if (!res.ok) {
    const errMsg = ((json.error as Record<string, unknown>)?.message as string) || `HTTP ${res.status}`;
    throw new Error(errMsg);
  }

  const choice = (json.choices as Array<Record<string, unknown>>)?.[0];
  const msg = (choice?.message as Record<string, unknown>) ?? {};
  const text = (msg.content as string) ?? "";
  const thinking = (msg.reasoning_content as string) ?? undefined;
  const rawCalls = (msg.tool_calls as Array<Record<string, unknown>>) ?? [];

  const toolCalls: UnifiedToolCall[] = rawCalls.map((tc, idx) => {
    const fn = (tc.function as Record<string, unknown>) ?? {};
    let parsedArgs: Record<string, unknown> = {};
    try {
      parsedArgs = JSON.parse(String(fn.arguments ?? "{}"));
    } catch {
      parsedArgs = {};
    }
    return {
      id: String(tc.id ?? `call_${Date.now()}_${idx}`),
      name: String(fn.name ?? ""),
      arguments: parsedArgs
    };
  });

  return { text, thinking, toolCalls };
}

async function callAnthropic(
  config: ProviderConfig,
  messages: UnifiedMessage[],
  tools: ToolDefinition[],
  signal?: AbortSignal
): Promise<ModelTurnResult> {
  const systemMsg = messages.find((m) => m.role === "system")?.content ?? "";
  const conversation: Array<Record<string, unknown>> = [];

  for (const m of messages) {
    if (m.role === "system") continue;
    if (m.role === "tool") {
      conversation.push({
        role: "user",
        content: [
          {
            type: "tool_result",
            tool_use_id: m.toolCallId,
            content: m.content
          }
        ]
      });
    } else if (m.role === "assistant" && m.toolCalls?.length) {
      const blocks: Array<Record<string, unknown>> = [];
      if (m.content) blocks.push({ type: "text", text: m.content });
      for (const tc of m.toolCalls) {
        blocks.push({ type: "tool_use", id: tc.id, name: tc.name, input: tc.arguments });
      }
      conversation.push({ role: "assistant", content: blocks });
    } else {
      conversation.push({ role: m.role, content: m.content });
    }
  }

  const claudeTools = tools.map((t) => ({
    name: t.name,
    description: t.description,
    input_schema: t.parameters
  }));

  const res = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    signal,
    headers: {
      "x-api-key": config.apiKey,
      "anthropic-version": "2023-06-01",
      "Content-Type": "application/json"
    },
    body: JSON.stringify({
      model: config.model,
      max_tokens: 4096,
      system: systemMsg || undefined,
      messages: conversation,
      tools: claudeTools
    })
  });

  const json = (await res.json()) as Record<string, unknown>;
  if (!res.ok) {
    const errMsg = ((json.error as Record<string, unknown>)?.message as string) || `Anthropic HTTP ${res.status}`;
    throw new Error(errMsg);
  }

  const contentBlocks = (json.content as Array<Record<string, unknown>>) ?? [];
  const texts: string[] = [];
  const toolCalls: UnifiedToolCall[] = [];

  for (const block of contentBlocks) {
    if (block.type === "text") {
      texts.push(String(block.text ?? ""));
    } else if (block.type === "tool_use") {
      toolCalls.push({
        id: String(block.id ?? `claude_${Date.now()}`),
        name: String(block.name ?? ""),
        arguments: (block.input as Record<string, unknown>) ?? {}
      });
    }
  }

  return { text: texts.join("\n"), toolCalls };
}

async function callGemini(
  config: ProviderConfig,
  messages: UnifiedMessage[],
  tools: ToolDefinition[],
  signal?: AbortSignal
): Promise<ModelTurnResult> {
  const systemMsg = messages.find((m) => m.role === "system")?.content ?? "";
  const contents: Array<Record<string, unknown>> = [];

  for (const m of messages) {
    if (m.role === "system") continue;
    if (m.role === "tool") {
      contents.push({
        role: "user",
        parts: [
          {
            functionResponse: {
              name: m.toolName ?? "tool",
              response: { result: m.content }
            }
          }
        ]
      });
    } else if (m.role === "assistant" && m.toolCalls?.length) {
      const parts: Array<Record<string, unknown>> = [];
      if (m.content) parts.push({ text: m.content });
      for (const tc of m.toolCalls) {
        const part: Record<string, unknown> = { functionCall: { name: tc.name, args: tc.arguments } };
        if (tc.thoughtSignature) part.thoughtSignature = tc.thoughtSignature;
        parts.push(part);
      }
      contents.push({ role: "model", parts });
    } else {
      contents.push({
        role: m.role === "assistant" ? "model" : "user",
        parts: [{ text: m.content }]
      });
    }
  }

  const declarations = tools.map((t) => ({
    name: t.name,
    description: t.description,
    parameters: {
      type: "OBJECT",
      properties: Object.fromEntries(
        Object.entries(t.parameters.properties).map(([k, v]) => [
          k,
          { ...v, type: v.type.toUpperCase() }
        ])
      ),
      required: t.parameters.required
    }
  }));

  const modelName = config.model.replace(/^models\//, "");
  const res = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(modelName)}:generateContent`,
    {
      method: "POST",
      signal,
      headers: {
        "x-goog-api-key": config.apiKey,
        "Content-Type": "application/json"
      },
      body: JSON.stringify({
        contents,
        systemInstruction: systemMsg ? { parts: [{ text: systemMsg }] } : undefined,
        tools: [{ functionDeclarations: declarations }]
      })
    }
  );

  const json = (await res.json()) as Record<string, unknown>;
  if (!res.ok) {
    const errMsg = ((json.error as Record<string, unknown>)?.message as string) || `Gemini HTTP ${res.status}`;
    throw new Error(errMsg);
  }

  const candidate = (json.candidates as Array<Record<string, unknown>>)?.[0];
  const parts = ((candidate?.content as Record<string, unknown>)?.parts as Array<Record<string, unknown>>) ?? [];
  const texts: string[] = [];
  const toolCalls: UnifiedToolCall[] = [];

  parts.forEach((part, idx) => {
    if (typeof part.text === "string") texts.push(part.text);
    const fnCall = part.functionCall as { name?: string; args?: Record<string, unknown> } | undefined;
    if (fnCall?.name) {
      const sig = (part.thoughtSignature as string | undefined) ?? (part.thought_signature as string | undefined);
      toolCalls.push({
        id: `gemini_${Date.now()}_${idx}`,
        name: fnCall.name,
        arguments: fnCall.args ?? {},
        thoughtSignature: sig
      });
    }
  });

  return { text: texts.join("\n"), toolCalls };
}
