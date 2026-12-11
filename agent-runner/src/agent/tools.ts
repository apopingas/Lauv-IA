import { SessionWorkspace } from "../sandbox/workspace.js";
import { githubClone, githubStatusDiff, githubCommitPush, githubCreatePr } from "../integrations/github.js";
import { gdriveList, gdriveDownload, gdriveUpload } from "../integrations/gdrive.js";

export interface ToolDefinition {
  name: string;
  description: string;
  parameters: {
    type: "object";
    properties: Record<string, { type: string; description: string }>;
    required: string[];
  };
}

export interface RunnerCredentials {
  githubToken?: string;
  driveToken?: string;
}

/** Contexto comprobado que reciben las tools que lo necesitan (subagentes). */
export interface ToolContext {
  providerConfig?: unknown;
  signal?: AbortSignal;
  depth?: number;
  onEvent?: (type: string, data: Record<string, unknown>) => void;
}

export interface ToolExecutionOutcome {
  stepKind: "workspace" | "command" | "read_file" | "edit_file" | "github" | "drive";
  title: string;
  command?: string;
  exitCode?: number;
  detail?: string;
  output: string;
  editedFilePath?: string;
}

export const AGENT_TOOLS: ToolDefinition[] = [
  {
    name: "workspace_info",
    description: "Inspecciona el entorno de trabajo aislado de la sesión, directorio raíz y archivos iniciales.",
    parameters: { type: "object", properties: {}, required: [] }
  },
  {
    name: "run_command",
    description: "Ejecuta un comando de terminal bash dentro del workspace aislado (instalar dependencias, compilar, correr tests o scripts).",
    parameters: {
      type: "object",
      properties: {
        command: { type: "string", description: "Comando bash a ejecutar." },
        cwd: { type: "string", description: "Subcarpeta relativa donde ejecutar el comando (opcional)." },
        timeout_ms: { type: "integer", description: "Timeout en milisegundos (opcional, por defecto 60000)." }
      },
      required: ["command"]
    }
  },
  {
    name: "list_files",
    description: "Lista archivos y carpetas en el workspace.",
    parameters: {
      type: "object",
      properties: {
        subpath: { type: "string", description: "Subcarpeta relativa (vacío para la raíz)." },
        max_depth: { type: "integer", description: "Profundidad máxima (por defecto 4)." }
      },
      required: []
    }
  },
  {
    name: "read_file",
    description: "Lee un archivo de texto, código o log por rango de líneas para no saturar el contexto.",
    parameters: {
      type: "object",
      properties: {
        path: { type: "string", description: "Ruta relativa del archivo." },
        start_line: { type: "integer", description: "Línea inicial (1-indexada, opcional)." },
        end_line: { type: "integer", description: "Línea final (opcional)." }
      },
      required: ["path"]
    }
  },
  {
    name: "write_file",
    description: "Crea o sobrescribe un archivo completo en el workspace.",
    parameters: {
      type: "object",
      properties: {
        path: { type: "string", description: "Ruta relativa del archivo." },
        content: { type: "string", description: "Contenido completo del archivo." }
      },
      required: ["path", "content"]
    }
  },
  {
    name: "patch_file",
    description: "Reemplaza un bloque exacto de código o texto dentro de un archivo existente.",
    parameters: {
      type: "object",
      properties: {
        path: { type: "string", description: "Ruta relativa del archivo." },
        target_content: { type: "string", description: "Fragmento exacto actual a reemplazar." },
        replacement_content: { type: "string", description: "Nuevo fragmento de reemplazo." }
      },
      required: ["path", "target_content", "replacement_content"]
    }
  },
  {
    name: "extract_zip",
    description: "Descomprime de forma segura un archivo .zip del workspace (con protección contra Zip Slip).",
    parameters: {
      type: "object",
      properties: {
        zip_path: { type: "string", description: "Ruta relativa del archivo .zip." },
        destination: { type: "string", description: "Carpeta destino relativa (opcional)." }
      },
      required: ["zip_path"]
    }
  },
  {
    name: "gdrive_list",
    description: "Lista o busca archivos y carpetas en Google Drive.",
    parameters: {
      type: "object",
      properties: {
        query: { type: "string", description: "Texto para buscar por nombre (opcional)." },
        folder_id: { type: "string", description: "ID de carpeta en Drive (opcional)." }
      },
      required: []
    }
  },
  {
    name: "gdrive_download",
    description: "Descarga un archivo de Google Drive (incluyendo .zip) al workspace de la sesión.",
    parameters: {
      type: "object",
      properties: {
        file_id: { type: "string", description: "ID del archivo en Google Drive." },
        dest_path: { type: "string", description: "Ruta destino relativa en el workspace (opcional)." }
      },
      required: ["file_id"]
    }
  },
  {
    name: "gdrive_upload",
    description: "Sube un archivo del workspace a Google Drive.",
    parameters: {
      type: "object",
      properties: {
        workspace_path: { type: "string", description: "Ruta relativa del archivo en el workspace." },
        name: { type: "string", description: "Nombre en Drive (opcional)." },
        parent_id: { type: "string", description: "ID de carpeta padre (opcional)." },
        file_id: { type: "string", description: "ID de archivo existente para sobrescribir (opcional)." }
      },
      required: ["workspace_path"]
    }
  },
  {
    name: "github_clone",
    description: "Clona un repositorio de GitHub dentro del workspace de la sesión.",
    parameters: {
      type: "object",
      properties: {
        repo: { type: "string", description: "Repositorio en formato owner/repo." },
        branch: { type: "string", description: "Rama a clonar (opcional)." },
        directory: { type: "string", description: "Carpeta destino en el workspace (opcional)." }
      },
      required: ["repo"]
    }
  },
  {
    name: "github_status_diff",
    description: "Muestra `git status` y `git diff` de un repositorio clonado en el workspace.",
    parameters: {
      type: "object",
      properties: {
        directory: { type: "string", description: "Carpeta del repositorio en el workspace." }
      },
      required: ["directory"]
    }
  },
  {
    name: "github_commit_push",
    description: "Hace `git add -A`, `git commit` y `git push` de los cambios en un repo clonado.",
    parameters: {
      type: "object",
      properties: {
        directory: { type: "string", description: "Carpeta del repositorio en el workspace." },
        message: { type: "string", description: "Mensaje de commit." },
        branch: { type: "string", description: "Nombre de rama nueva o existente (opcional)." }
      },
      required: ["directory", "message"]
    }
  },
  {
    name: "search_files",
    description: "Busca texto literal (sin distinguir mayúsculas) en archivos de texto del workspace, como `rg`/`grep`: devuelve ruta, línea y fragmento. Úsala para localizar definiciones/usos antes de leer archivos enteros.",
    parameters: {
      type: "object",
      properties: {
        query: { type: "string", description: "Texto literal a buscar." },
        subpath: { type: "string", description: "Subcarpeta donde buscar (opcional)." }
      },
      required: ["query"]
    }
  },
  {
    name: "spawn_subagent",
    description: "Lanza un subagente aislado (mismo workspace, contexto limpio y límite de iteraciones propio) para una subtarea acotada: explorar, revisar archivos, o ejecutar/verificar algo concreto. Devuelve solo el resumen final, sin contaminar el contexto principal. Úsalo para tareas paralelas o de solo lectura; no lo uses para la tarea principal.",
    parameters: {
      type: "object",
      properties: {
        task: { type: "string", description: "Instrucción completa y autocontenida para el subagente." },
        agent_type: { type: "string", description: "Tipo: 'explore' (solo lectura/búsqueda) o 'general' (puede editar y ejecutar). Por defecto 'general'." },
        max_iterations: { type: "integer", description: "Límite de iteraciones del subagente (opcional, por defecto 8, máx. 15)." }
      },
      required: ["task"]
    }
  },
  {
    name: "github_create_pr",
    description: "Crea un Pull Request en GitHub.",
    parameters: {
      type: "object",
      properties: {
        owner: { type: "string", description: "Dueño del repositorio." },
        repo: { type: "string", description: "Nombre del repositorio." },
        title: { type: "string", description: "Título del PR." },
        head: { type: "string", description: "Rama origen con los cambios." },
        base: { type: "string", description: "Rama destino (por defecto 'main')." },
        body: { type: "string", description: "Descripción del PR." }
      },
      required: ["owner", "repo", "title", "head"]
    }
  }
];

export function previewToolStep(name: string, args: Record<string, unknown>): {
  stepKind: ToolExecutionOutcome["stepKind"];
  title: string;
  command?: string;
} {
  switch (name) {
    case "workspace_info":
      return { stepKind: "workspace", title: "Workspace" };
    case "list_files":
      return { stepKind: "workspace", title: "Listando archivos del workspace" };
    case "extract_zip":
      return { stepKind: "workspace", title: `Descomprimiendo ${String(args.zip_path ?? "archivo.zip")}` };
    case "search_files":
      return { stepKind: "workspace", title: `Buscando «${String(args.query ?? "")}»…` };
    case "spawn_subagent":
      return { stepKind: "command", title: `Subagente: ${String(args.task ?? "").slice(0, 60)}…` };
    case "run_command":
      return { stepKind: "command", title: "Ran a command", command: String(args.command ?? "") };
    case "read_file":
      return { stepKind: "read_file", title: `Read ${String(args.path ?? "file")}` };
    case "write_file":
    case "patch_file":
      return { stepKind: "edit_file", title: `Edited ${String(args.path ?? "file")}` };
    case "github_clone":
    case "github_status_diff":
    case "github_commit_push":
    case "github_create_pr":
      return { stepKind: "github", title: `GitHub: ${name.replace("github_", "")}` };
    case "gdrive_list":
    case "gdrive_download":
    case "gdrive_upload":
      return { stepKind: "drive", title: `Google Drive: ${name.replace("gdrive_", "")}` };
    default:
      return { stepKind: "workspace", title: name };
  }
}

export async function executeToolCall(
  name: string,
  args: Record<string, unknown>,
  workspace: SessionWorkspace,
  credentials: RunnerCredentials,
  ctx?: ToolContext
): Promise<ToolExecutionOutcome> {
  try {
    switch (name) {
      case "workspace_info": {
        const info = workspace.workspaceInfo();
        return {
          stepKind: "workspace",
          title: "Workspace listo",
          detail: JSON.stringify(info, null, 2),
          output: JSON.stringify(info)
        };
      }

      case "list_files": {
        const files = workspace.listFiles(String(args.subpath ?? ""), Number(args.max_depth ?? 4));
        const preview = files.slice(0, 25).map((f) => `${f.type === "dir" ? "📁" : "📄"} ${f.path}`).join("\n");
        return {
          stepKind: "workspace",
          title: `Workspace (${files.length} elementos)`,
          detail: preview,
          output: JSON.stringify(files)
        };
      }

      case "read_file": {
        const filePath = String(args.path ?? "");
        const start = args.start_line ? Number(args.start_line) : undefined;
        const end = args.end_line ? Number(args.end_line) : undefined;
        const res = workspace.readFile(filePath, start, end);
        return {
          stepKind: "read_file",
          title: `Leyó ${filePath} (L${res.start_line}-${res.end_line})`,
          detail: String(res.content).slice(0, 1500),
          output: JSON.stringify(res)
        };
      }

      case "write_file": {
        const filePath = String(args.path ?? "");
        const content = String(args.content ?? "");
        const res = workspace.writeFile(filePath, content);
        return {
          stepKind: "edit_file",
          title: `Escribió ${filePath}`,
          detail: `${res.lines} líneas (${res.bytes} bytes)`,
          output: JSON.stringify(res),
          editedFilePath: filePath
        };
      }

      case "patch_file": {
        const filePath = String(args.path ?? "");
        const target = String(args.target_content ?? "");
        const replacement = String(args.replacement_content ?? "");
        const res = workspace.patchFile(filePath, target, replacement);
        return {
          stepKind: "edit_file",
          title: `Actualizó ${filePath}`,
          detail: `Archivo parcheado (${res.lines} líneas)`,
          output: JSON.stringify(res),
          editedFilePath: filePath
        };
      }

      case "search_files": {
        const query = String(args.query ?? "");
        const subpath = String(args.subpath ?? "");
        const hits = workspace.searchFiles(query, subpath);
        return {
          stepKind: "workspace",
          title: `Buscó «${query}» (${hits.length} coincidencias)`,
          detail: hits.slice(0, 25).map((h) => `${h.path}:${h.line} ${h.text}`).join("\n"),
          output: JSON.stringify(hits)
        };
      }

      case "spawn_subagent": {
        const task = String(args.task ?? "").trim();
        if (!task) throw new Error("spawn_subagent requiere `task`.");
        const agentType = String(args.agent_type ?? "general").toLowerCase() === "explore" ? "explore" : "general";
        const maxIter = Math.min(15, Math.max(1, Number(args.max_iterations ?? 8) || 8));
        const depth = ctx?.depth ?? 0;
        if (depth >= 1) {
          return {
            stepKind: "command",
            title: "Subagente denegado (profundidad máxima)",
            output: JSON.stringify({ error: "Los subagentes no pueden lanzar otros subagentes (profundidad máxima 1)." })
          };
        }
        if (!ctx?.providerConfig) {
          throw new Error("spawn_subagent no disponible en este contexto.");
        }
        ctx.onEvent?.("subagent_start", { task: task.slice(0, 120), agent_type: agentType });
        // Importación diferida para evitar ciclo loop <-> tools.
        const { runSubLoop } = await import("./loop.js");
        const sub = await runSubLoop({
          task,
          agentType,
          workspace,
          credentials,
          providerConfig: ctx.providerConfig as never,
          signal: ctx.signal,
          maxIterations: maxIter,
          depth: depth + 1,
          onEvent: ctx.onEvent
        });
        ctx.onEvent?.("subagent_done", { task: task.slice(0, 120), agent_type: agentType, summary_chars: sub.summary.length });
        return {
          stepKind: "command",
          title: `Subagente (${agentType}) terminó`,
          detail: sub.summary.slice(0, 1500),
          output: JSON.stringify({ summary: sub.summary, iterations: sub.iterations, edited_files: sub.editedFiles })
        };
      }

      case "extract_zip": {
        const zipPath = String(args.zip_path ?? "");
        const dest = args.destination ? String(args.destination) : undefined;
        const res = workspace.extractZip(zipPath, dest);
        return {
          stepKind: "workspace",
          title: `Descomprimió ${zipPath} (${res.extracted_count} archivos)`,
          detail: (res.files as string[]).slice(0, 20).join("\n"),
          output: JSON.stringify(res)
        };
      }

      case "run_command": {
        const command = String(args.command ?? "");
        const cwd = String(args.cwd ?? "");
        const timeout = args.timeout_ms ? Number(args.timeout_ms) : undefined;
        const res = await workspace.runCommand(command, timeout, cwd);
        const combined = [res.stdout, res.stderr].filter(Boolean).join("\n--- stderr ---\n");
        return {
          stepKind: "command",
          title: "Ran a command",
          command,
          exitCode: res.exitCode,
          detail: combined || "(sin salida)",
          output: JSON.stringify(res)
        };
      }

      case "gdrive_list": {
        const res = await gdriveList(
          credentials.driveToken ?? "",
          args.query ? String(args.query) : undefined,
          args.folder_id ? String(args.folder_id) : undefined
        );
        return {
          stepKind: "drive",
          title: "Listó Google Drive",
          detail: JSON.stringify(res, null, 2).slice(0, 1500),
          output: JSON.stringify(res)
        };
      }

      case "gdrive_download": {
        const fileId = String(args.file_id ?? "");
        const dest = args.dest_path ? String(args.dest_path) : undefined;
        const res = await gdriveDownload(workspace, credentials.driveToken ?? "", fileId, dest);
        return {
          stepKind: "drive",
          title: `Descargó ${String(res.workspace_path)} de Drive`,
          detail: `${res.bytes} bytes`,
          output: JSON.stringify(res)
        };
      }

      case "gdrive_upload": {
        const wsPath = String(args.workspace_path ?? "");
        const res = await gdriveUpload(
          workspace,
          credentials.driveToken ?? "",
          wsPath,
          args.name ? String(args.name) : undefined,
          args.parent_id ? String(args.parent_id) : undefined,
          args.file_id ? String(args.file_id) : undefined
        );
        return {
          stepKind: "drive",
          title: `Subió ${wsPath} a Drive`,
          detail: JSON.stringify(res),
          output: JSON.stringify(res)
        };
      }

      case "github_clone": {
        const repo = String(args.repo ?? "");
        const res = await githubClone(
          workspace,
          credentials.githubToken ?? "",
          repo,
          args.branch ? String(args.branch) : undefined,
          args.directory ? String(args.directory) : undefined
        );
        return {
          stepKind: "github",
          title: `Clonó ${repo}`,
          detail: String(res.output ?? ""),
          output: JSON.stringify(res)
        };
      }

      case "github_status_diff": {
        const dir = String(args.directory ?? "");
        const res = await githubStatusDiff(workspace, dir);
        return {
          stepKind: "github",
          title: `Git status/diff (${dir})`,
          detail: String(res.status ?? ""),
          output: JSON.stringify(res)
        };
      }

      case "github_commit_push": {
        const dir = String(args.directory ?? "");
        const msg = String(args.message ?? "Update from Lauv Agent");
        const res = await githubCommitPush(
          workspace,
          credentials.githubToken ?? "",
          dir,
          msg,
          args.branch ? String(args.branch) : undefined
        );
        return {
          stepKind: "github",
          title: `Push a rama ${String(res.branch)}`,
          detail: msg,
          output: JSON.stringify(res)
        };
      }

      case "github_create_pr": {
        const res = await githubCreatePr(
          credentials.githubToken ?? "",
          String(args.owner ?? ""),
          String(args.repo ?? ""),
          String(args.title ?? ""),
          String(args.head ?? ""),
          String(args.base ?? "main"),
          String(args.body ?? "")
        );
        return {
          stepKind: "github",
          title: `PR #${String(res.number)} creado`,
          detail: String(res.url ?? ""),
          output: JSON.stringify(res)
        };
      }

      default:
        return {
          stepKind: "workspace",
          title: `Herramienta desconocida: ${name}`,
          output: JSON.stringify({ error: `Unknown tool: ${name}` })
        };
    }
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return {
      stepKind: name.startsWith("github_") ? "github" : name.startsWith("gdrive_") ? "drive" : "workspace",
      title: `Error en ${name}`,
      detail: message,
      output: JSON.stringify({ error: message })
    };
  }
}
