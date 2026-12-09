import path from "node:path";
import { SessionWorkspace } from "../sandbox/workspace.js";

export async function githubClone(
  workspace: SessionWorkspace,
  token: string,
  repoFullName: string,
  branch?: string,
  folderName?: string
): Promise<Record<string, unknown>> {
  if (!token) throw new Error("Falta el token de GitHub.");
  const cleanRepo = repoFullName.replace(/^https?:\/\/github\.com\//, "").replace(/\.git$/, "").trim();
  const targetDir = folderName?.trim() || cleanRepo.split("/").pop() || "repo";
  workspace.resolveSafe(targetDir);

  const authUrl = `https://x-access-token:${encodeURIComponent(token)}@github.com/${cleanRepo}.git`;
  const branchFlag = branch?.trim() ? `-b ${shellQuote(branch.trim())} ` : "";
  const res = await workspace.runCommand(`git clone --depth 1 ${branchFlag}${shellQuote(authUrl)} ${shellQuote(targetDir)}`);
  if (res.exitCode !== 0) {
    throw new Error(res.stderr || res.stdout || "No se pudo clonar el repositorio.");
  }
  return { ok: true, repo: cleanRepo, directory: targetDir, output: res.stdout || res.stderr };
}

export async function githubStatusDiff(
  workspace: SessionWorkspace,
  repoDir: string
): Promise<Record<string, unknown>> {
  const statusRes = await workspace.runCommand("git status --short", 15_000, repoDir);
  const diffRes = await workspace.runCommand("git diff", 15_000, repoDir);
  return {
    directory: repoDir,
    status: statusRes.stdout,
    diff: diffRes.stdout.slice(0, 20_000)
  };
}

export async function githubCommitPush(
  workspace: SessionWorkspace,
  token: string,
  repoDir: string,
  message: string,
  branch?: string
): Promise<Record<string, unknown>> {
  if (!token) throw new Error("Falta el token de GitHub.");
  const targetBranch = branch?.trim();
  if (targetBranch) {
    const checkout = await workspace.runCommand(`git checkout -B ${shellQuote(targetBranch)}`, 15_000, repoDir);
    if (checkout.exitCode !== 0) throw new Error(checkout.stderr || "No se pudo crear/cambiar de rama.");
  }

  await workspace.runCommand("git config user.name 'Lauv Agent'", 5_000, repoDir);
  await workspace.runCommand("git config user.email 'agent@lauv.app'", 5_000, repoDir);

  const addRes = await workspace.runCommand("git add -A", 15_000, repoDir);
  if (addRes.exitCode !== 0) throw new Error(addRes.stderr);

  const commitRes = await workspace.runCommand(`git commit -m ${shellQuote(message)}`, 15_000, repoDir);
  if (commitRes.exitCode !== 0 && !commitRes.stdout.includes("nothing to commit")) {
    throw new Error(commitRes.stderr || commitRes.stdout);
  }

  const branchRes = await workspace.runCommand("git rev-parse --abbrev-ref HEAD", 5_000, repoDir);
  const currentBranch = branchRes.stdout.trim() || "main";
  const pushRes = await workspace.runCommand(`git push -u origin ${shellQuote(currentBranch)}`, 30_000, repoDir);
  if (pushRes.exitCode !== 0) {
    throw new Error(pushRes.stderr || pushRes.stdout || "Error al hacer git push.");
  }

  return {
    ok: true,
    directory: path.normalize(repoDir),
    branch: currentBranch,
    commit_message: message,
    output: pushRes.stdout || pushRes.stderr
  };
}

export async function githubCreatePr(
  token: string,
  owner: string,
  repo: string,
  title: string,
  head: string,
  base = "main",
  body = ""
): Promise<Record<string, unknown>> {
  if (!token) throw new Error("Falta el token de GitHub.");
  const res = await fetch(`https://api.github.com/repos/${owner}/${repo}/pulls`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: "application/vnd.github+json",
      "Content-Type": "application/json"
    },
    body: JSON.stringify({ title, head, base, body })
  });
  const data = (await res.json()) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error((data.message as string) || "No se pudo crear el Pull Request.");
  }
  return {
    ok: true,
    number: data.number,
    url: data.html_url,
    title: data.title
  };
}

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, "'\\''")}'`;
}
