import fs from "node:fs";
import path from "node:path";
import { SessionWorkspace } from "../sandbox/workspace.js";

export async function gdriveList(
  token: string,
  query?: string,
  folderId?: string
): Promise<Record<string, unknown>> {
  if (!token) throw new Error("Falta el Access Token de Google Drive.");
  const clauses = ["trashed = false"];
  if (folderId?.trim()) {
    clauses.push(`'${folderId.trim().replace(/'/g, "\\'")}' in parents`);
  }
  if (query?.trim()) {
    clauses.push(`name contains '${query.trim().replace(/'/g, "\\'")}'`);
  }
  const params = new URLSearchParams({
    q: clauses.join(" and "),
    pageSize: "50",
    fields: "files(id,name,mimeType,size,parents,modifiedTime)"
  });
  const res = await fetch(`https://www.googleapis.com/drive/v3/files?${params.toString()}`, {
    headers: { Authorization: `Bearer ${token}` }
  });
  const json = (await res.json()) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error(((json.error as Record<string, unknown>)?.message as string) || "Error listando Google Drive.");
  }
  return { files: json.files ?? [] };
}

export async function gdriveDownload(
  workspace: SessionWorkspace,
  token: string,
  fileId: string,
  destPath?: string
): Promise<Record<string, unknown>> {
  if (!token) throw new Error("Falta el Access Token de Google Drive.");
  const metaRes = await fetch(`https://www.googleapis.com/drive/v3/files/${fileId}?fields=id,name,mimeType`, {
    headers: { Authorization: `Bearer ${token}` }
  });
  const meta = (await metaRes.json()) as { name?: string; mimeType?: string };
  if (!metaRes.ok) throw new Error("No se pudo obtener la metadata del archivo en Drive.");

  const dlRes = await fetch(`https://www.googleapis.com/drive/v3/files/${fileId}?alt=media`, {
    headers: { Authorization: `Bearer ${token}` }
  });
  if (!dlRes.ok) throw new Error("No se pudo descargar el archivo desde Drive.");

  const buf = Buffer.from(await dlRes.arrayBuffer());
  const targetRel = destPath?.trim() || meta.name || `drive_${fileId}`;
  const full = workspace.resolveSafe(targetRel);
  fs.mkdirSync(path.dirname(full), { recursive: true });
  fs.writeFileSync(full, buf);

  return { ok: true, workspace_path: targetRel, bytes: buf.length, mimeType: meta.mimeType };
}

export async function gdriveUpload(
  workspace: SessionWorkspace,
  token: string,
  workspacePath: string,
  name?: string,
  parentId?: string,
  fileId?: string
): Promise<Record<string, unknown>> {
  if (!token) throw new Error("Falta el Access Token de Google Drive.");
  const full = workspace.resolveSafe(workspacePath);
  if (!fs.existsSync(full)) throw new Error(`Archivo no encontrado en workspace: ${workspacePath}`);

  const fileData = fs.readFileSync(full);
  const resolvedName = name?.trim() || path.basename(full);

  if (fileId?.trim()) {
    const res = await fetch(`https://www.googleapis.com/upload/drive/v3/files/${fileId.trim()}?uploadType=media&fields=id,name`, {
      method: "PATCH",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/octet-stream"
      },
      body: fileData
    });
    const out = (await res.json()) as Record<string, unknown>;
    if (!res.ok) throw new Error("No se pudo actualizar el archivo en Google Drive.");
    return { ok: true, ...out };
  }

  const metadata: Record<string, unknown> = { name: resolvedName };
  if (parentId?.trim()) metadata.parents = [parentId.trim()];

  const boundary = `LauvRunnerBoundary-${Date.now()}`;
  const preamble = Buffer.from(
    `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify(metadata)}\r\n` +
      `--${boundary}\r\nContent-Type: application/octet-stream\r\n\r\n`,
    "utf8"
  );
  const epilogue = Buffer.from(`\r\n--${boundary}--\r\n`, "utf8");
  const body = Buffer.concat([preamble, fileData, epilogue]);

  const res = await fetch("https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": `multipart/related; boundary=${boundary}`
    },
    body
  });
  const out = (await res.json()) as Record<string, unknown>;
  if (!res.ok) throw new Error("No se pudo subir el archivo a Google Drive.");
  return { ok: true, ...out };
}
