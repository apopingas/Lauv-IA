import fs from "node:fs";
import path from "node:path";
import { spawn } from "node:child_process";
import AdmZip from "adm-zip";

export interface CommandResult {
  command: string;
  exitCode: number;
  stdout: string;
  stderr: string;
  timedOut: boolean;
  summary: string;
}

export class SessionWorkspace {
  readonly sessionId: string;
  readonly rootDir: string;

  constructor(sessionId: string, workspaceBase = process.env.WORKSPACE_ROOT || "/workspace") {
    const safeId = sessionId.replace(/[^a-zA-Z0-9_-]/g, "_");
    this.sessionId = safeId;
    this.rootDir = path.resolve(workspaceBase, `session_${safeId}`);
    fs.mkdirSync(this.rootDir, { recursive: true });
  }

  /** Resuelve una ruta relativa garantizando que nunca escape del sandbox de la sesión. */
  resolveSafe(relativePath = ""): string {
    const clean = relativePath.replace(/^\/+/, "");
    const target = path.resolve(this.rootDir, clean);
    if (target !== this.rootDir && !target.startsWith(this.rootDir + path.sep)) {
      throw new Error(`Acceso denegado fuera del workspace: ${relativePath}`);
    }
    return target;
  }

  workspaceInfo(): Record<string, unknown> {
    const entries = fs.readdirSync(this.rootDir);
    return {
      session_id: this.sessionId,
      root_dir: this.rootDir,
      top_level_entries: entries.slice(0, 100),
      node_version: process.version,
      platform: process.platform
    };
  }

  listFiles(subpath = "", maxDepth = 4): Array<{ path: string; type: "file" | "dir"; size: number }> {
    const startDir = this.resolveSafe(subpath);
    if (!fs.existsSync(startDir)) {
      throw new Error(`Ruta no encontrada: ${subpath || "."}`);
    }
    const results: Array<{ path: string; type: "file" | "dir"; size: number }> = [];

    const walk = (dir: string, depth: number) => {
      if (depth > maxDepth || results.length >= 400) return;
      const items = fs.readdirSync(dir, { withFileTypes: true });
      for (const item of items) {
        if (item.name === ".git" || item.name === "node_modules") continue;
        const full = path.join(dir, item.name);
        const rel = path.relative(this.rootDir, full);
        if (item.isDirectory()) {
          results.push({ path: rel, type: "dir", size: 0 });
          walk(full, depth + 1);
        } else {
          const stat = fs.statSync(full);
          results.push({ path: rel, type: "file", size: stat.size });
        }
        if (results.length >= 400) break;
      }
    };

    walk(startDir, 0);
    return results;
  }

  readFile(filePath: string, startLine?: number, endLine?: number): Record<string, unknown> {
    const full = this.resolveSafe(filePath);
    if (!fs.existsSync(full) || fs.statSync(full).isDirectory()) {
      throw new Error(`Archivo no encontrado: ${filePath}`);
    }
    const raw = fs.readFileSync(full, "utf8");
    const lines = raw.split(/\r?\n/);
    const totalLines = lines.length;

    const from = Math.max(1, startLine ?? 1);
    const to = Math.min(totalLines, endLine ?? Math.min(totalLines, from + 299));
    const slice = lines.slice(from - 1, to);
    const numbered = slice.map((line, i) => `${from + i}: ${line}`).join("\n");

    return {
      path: filePath,
      total_lines: totalLines,
      start_line: from,
      end_line: to,
      content: numbered.slice(0, 40_000)
    };
  }

  /** Busca texto literal (sin distinguir mayúsculas) en archivos de texto. Equivale a `rg` básico. */
  searchFiles(query: string, subpath = ""): Array<{ path: string; line: number; text: string }> {
    const needle = query.trim();
    if (!needle) return [];
    const files = this.listFiles(subpath, 6);
    const hits: Array<{ path: string; line: number; text: string }> = [];
    const lowerNeedle = needle.toLowerCase();
    for (const f of files) {
      if (f.type !== "file") continue;
      let raw: string;
      try {
        raw = fs.readFileSync(this.resolveSafe(f.path), "utf8");
      } catch {
        continue;
      }
      if (raw.includes("\0")) continue; // binario
      const lines = raw.split(/\r?\n/);
      for (let i = 0; i < lines.length; i++) {
        if (lines[i].toLowerCase().includes(lowerNeedle)) {
          hits.push({ path: f.path, line: i + 1, text: lines[i].trim().slice(0, 240) });
          if (hits.length >= 120) return hits;
        }
      }
    }
    return hits;
  }

  /** Escribe bytes decodificados desde base64 (para .zip y otros binarios subidos desde iOS). */
  writeBinaryBase64(filePath: string, base64: string): Record<string, unknown> {
    const full = this.resolveSafe(filePath);
    fs.mkdirSync(path.dirname(full), { recursive: true });
    const buf = Buffer.from(base64, "base64");
    fs.writeFileSync(full, buf);
    return { ok: true, path: filePath, bytes: buf.length };
  }

  /** Lista las entradas de un ZIP sin extraerlo (para informar al agente de lo que contiene). */
  zipEntryNames(zipPath: string): string[] {
    const fullZip = this.resolveSafe(zipPath);
    if (!fs.existsSync(fullZip)) return [];
    const zip = new AdmZip(fullZip);
    return zip.getEntries().map((e) => e.entryName.replace(/\\/g, "/")).filter(Boolean);
  }

  writeFile(filePath: string, content: string): Record<string, unknown> {
    const full = this.resolveSafe(filePath);
    fs.mkdirSync(path.dirname(full), { recursive: true });
    fs.writeFileSync(full, content, "utf8");
    return {
      ok: true,
      path: filePath,
      bytes: Buffer.byteLength(content, "utf8"),
      lines: content.split(/\r?\n/).length
    };
  }

  patchFile(filePath: string, targetContent: string, replacementContent: string): Record<string, unknown> {
    const full = this.resolveSafe(filePath);
    if (!fs.existsSync(full)) {
      throw new Error(`Archivo no encontrado: ${filePath}`);
    }
    const current = fs.readFileSync(full, "utf8");
    if (!current.includes(targetContent)) {
      throw new Error(`No se encontró el bloque exacto a reemplazar en ${filePath}.`);
    }
    const updated = current.replace(targetContent, replacementContent);
    fs.writeFileSync(full, updated, "utf8");
    return {
      ok: true,
      path: filePath,
      lines: updated.split(/\r?\n/).length
    };
  }

  extractZip(zipPath: string, destination?: string): Record<string, unknown> {
    const fullZip = this.resolveSafe(zipPath);
    if (!fs.existsSync(fullZip)) {
      throw new Error(`ZIP no encontrado: ${zipPath}`);
    }
    const defaultDest = path.basename(zipPath, path.extname(zipPath)) || "extracted";
    const destRel = (destination && destination.trim()) || defaultDest;
    const destDir = this.resolveSafe(destRel);
    fs.mkdirSync(destDir, { recursive: true });

    const zip = new AdmZip(fullZip);
    const extracted: string[] = [];

    for (const entry of zip.getEntries()) {
      const normalized = entry.entryName.replace(/\\/g, "/");
      const targetPath = path.resolve(destDir, normalized);
      // Prevención estricta contra Zip Slip
      if (targetPath !== destDir && !targetPath.startsWith(destDir + path.sep)) {
        throw new Error(`Zip Slip bloqueado en entrada: ${entry.entryName}`);
      }
      if (entry.isDirectory) {
        fs.mkdirSync(targetPath, { recursive: true });
      } else {
        fs.mkdirSync(path.dirname(targetPath), { recursive: true });
        fs.writeFileSync(targetPath, entry.getData());
        extracted.push(path.relative(this.rootDir, targetPath));
      }
    }

    return {
      ok: true,
      destination: destRel,
      extracted_count: extracted.length,
      files: extracted.slice(0, 120)
    };
  }

  runCommand(
    command: string,
    timeoutMs = Number(process.env.COMMAND_TIMEOUT_MS || 60_000),
    cwdRelative = ""
  ): Promise<CommandResult> {
    const cwd = this.resolveSafe(cwdRelative);
    return new Promise((resolve) => {
      const child = spawn("bash", ["-lc", command], {
        cwd,
        env: { ...process.env, PAGER: "cat" }
      });

      let stdout = "";
      let stderr = "";
      let timedOut = false;

      const timer = setTimeout(() => {
        timedOut = true;
        child.kill("SIGKILL");
      }, timeoutMs);

      child.stdout.on("data", (chunk: Buffer) => {
        if (stdout.length < 64_000) stdout += chunk.toString("utf8");
      });

      child.stderr.on("data", (chunk: Buffer) => {
        if (stderr.length < 32_000) stderr += chunk.toString("utf8");
      });

      child.on("close", (code) => {
        clearTimeout(timer);
        const exitCode = code ?? (timedOut ? 124 : 1);
        const trimmedOut = summarizeOutput(stdout, 8_000);
        const trimmedErr = summarizeOutput(stderr, 4_000);
        const summary = timedOut
          ? `Comando cancelado por timeout (${timeoutMs}ms)`
          : `Exit ${exitCode}`;

        resolve({
          command,
          exitCode,
          stdout: trimmedOut,
          stderr: trimmedErr,
          timedOut,
          summary
        });
      });
    });
  }
}

function summarizeOutput(text: string, maxChars: number): string {
  const clean = text.trim();
  if (clean.length <= maxChars) return clean;
  const head = clean.slice(0, Math.floor(maxChars * 0.45));
  const tail = clean.slice(-Math.floor(maxChars * 0.45));
  return `${head}\n\n... [${clean.length - head.length - tail.length} caracteres omitidos] ...\n\n${tail}`;
}
