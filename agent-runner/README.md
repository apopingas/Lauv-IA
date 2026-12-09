# Lauv Agent Runner

Servidor remoto de ejecución para el modo **Agente Autónomo** de Lauv AI en iOS.

## Requisitos
- Docker (recomendado) o Node.js 20+, `git`, `python3`, `curl`.

## Despliegue rápido en VPS con Docker

```bash
cd agent-runner
cp .env.example .env
# Edita .env y coloca un RUNNER_TOKEN seguro

docker build -t lauv-agent-runner .
docker run -d \
  --name lauv-runner \
  --restart unless-stopped \
  -p 8787:8787 \
  --env-file .env \
  -v lauv_workspaces:/workspace \
  lauv-agent-runner
```

## Despliegue local sin Docker

```bash
cd agent-runner
npm install
npm run build
RUNNER_TOKEN=mi-token WORKSPACE_ROOT=/tmp/lauv-workspace npm start
```

## Conectar desde Lauv AI (iOS)
1. Abre **Ajustes → Runner Remoto (Agente)** en la app.
2. Activa **Usar Runner Remoto**.
3. Ingresa la URL pública (ej. `https://runner.tudominio.com` o `http://TU_IP:8787`) y el `RUNNER_TOKEN`.
4. Asegúrate de tener tus API Keys de IA, GitHub y Google Drive conectadas en la app (se envían por sesión al iniciar la tarea).
