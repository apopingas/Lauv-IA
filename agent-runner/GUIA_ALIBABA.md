# Desplegar el Agent Runner en Alibaba Cloud (nube, sin tu PC)

> **Sí: todo va en la nube.** Creas un servidor virtual en Alibaba (ECS),
> dentro instalas Docker y levantas este runner. Tu PC solo se usa una vez,
> para entrar por SSH y pegar los comandos. Después puedes apagar el PC:
> el servidor sigue encendido en Alibaba y la app lo usa desde el iPhone.

---

## 0. Qué necesitas

- Cuenta de Alibaba Cloud con **verificación de identidad** hecha y tarjeta
  válida (Visa/Mastercard/AMEX) asociada. Sin eso no hay trial ECS.
- Un Free Trial ECS disponible (personal: cuota ¥300 / 3 meses, o revisa si
  te ofrecen el Lightweight 2vCPU/16G).

## 1. Crear la instancia (gratis con el trial)

1. Entra en el **Free Trial Center** y reclama **ECS Free Trial (Personal)**.
2. Al crear la instancia elige:
   - **Región: Hong Kong** (fuera de China continental → sin ICP, y con
     200 GB/mes de tráfico gratis fuera de China).
   - **Tipo:** el más barato que te deje el trial (ej. 2 vCPU / 2–4 GiB, o el
     «economy» `ecs.e-c1m2` si aparece). 1 GiB va justo con Docker.
   - **Sistema operativo:** Ubuntu 24.04 (o 22.04).
   - **Disco del sistema:** 40 GiB ESSD/SSD.
   - **Red:** asignar IP pública + Elastic IP si te la dan gratis.
   - **Seguridad:** crea un grupo de seguridad y abre:
     - `22/tcp` desde **tu IP** (SSH) — o `0.0.0.0/0` solo mientras configuras.
     - `8787/tcp` desde `0.0.0.0/0` (solo para la prueba inicial por HTTP;
       luego pones HTTPS delante y cierras este puerto).
   - **Acceso:** par de claves SSH o contraseña temporal (guárdala).
3. Lanza la instancia y anota su **IP pública**.

> ⚠️ **Ojo con el trial:** la cuota se gasta por horas y dura máx. 3 meses.
> Al expirar, la instancia **no se libera sola: sigue facturando**. Antes de
> que expire, libera el ECS (o conviértelo a suscripción barata) en la consola.

## 2. Entrar por SSH (desde tu PC, una sola vez)

```bash
ssh root@TU_IP_PUBLICA
```

Si el trial te crea otro usuario, usa ese y `sudo -i`.

## 3. Preparar el servidor

```bash
apt-get update && apt-get install -y git curl
# Swap de seguridad si la instancia es de 1–2 GiB:
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
```

Instala Docker (método oficial):

```bash
curl -fsSL https://get.docker.com | sh
systemctl enable --now docker
docker compose version
```

## 4. Subir y arrancar el runner

```bash
cd /opt
git clone https://github.com/apopingas/Lauv-IA.git
cd Lauv-IA/agent-runner
cp .env.example .env
nano .env        # pon un RUNNER_TOKEN largo y aleatorio
```

Publica el puerto **solo para la prueba** (luego irá detrás de HTTPS):

```bash
nano docker-compose.yml   # añade bajo lauv-runner:
#    ports:
#      - "8787:8787"
docker compose up -d --build
curl http://localhost:8787/health
docker compose logs -f --tail=50
```

Deberías ver `{"ok":true,"service":"lauv-agent-runner",...}`.

## 5. Conectar la app iOS

1. Compila e instala la app (IPA de GitHub Actions o Xcode).
2. En la app: **Ajustes → Runner Remoto (Modo Agente)**
   - Activa «Activar Runner Remoto».
   - **URL:** `http://TU_IP_PUBLICA:8787`
   - **Token:** el mismo `RUNNER_TOKEN` del `.env`.
3. En el chat, activa el **toggle de agente** (icono terminal).
4. Prueba: «Clona apopingas/Lauv-IA en el workspace y dime qué archivos hay».

> La app tiene una excepción ATS solo para `localhost`. Para una IP
> pública por HTTP necesitarás HTTPS (paso 6) o compilar con esa excepción.
> **HTTPS es lo correcto en producción**: sin él, tu token y tus API keys
> viajan en claro.

## 6. HTTPS delante (Caddy, recomendado)

Con un dominio apuntando a la IP del ECS (registro A):

```bash
apt-get install -y debian-keyring debian-archive-keyring apt-transport-https
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
  | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
  | tee /etc/apt/sources.list.d/caddy-stable.list
apt-get update && apt-get install -y caddy
```

```bash
cat > /etc/caddy/Caddyfile <<'EOF'
runner.tudominio.com {
    reverse_proxy 127.0.0.1:8787
}
EOF
systemctl reload caddy
```

- En la app usa `https://runner.tudominio.com`.
- Cierra el puerto `8787` en el grupo de seguridad (déjalo solo dentro).
- Caddy obtiene el certificado solo (Let's Encrypt).

## 7. Día a día

```bash
cd /opt/Lauv-IA/agent-runner
docker compose logs -f          # ver qué hace el agente
docker compose restart          # reiniciar tras cambiar .env
git pull && docker compose up -d --build   # actualizar
```

En la consola de Alibaba, vigila el consumo de la cuota del trial
(ECS → consola: «Free quota» / cuando baje del 20%, decide: liberar o pagar).

---

### Resumen en una línea

Crea el ECS en Hong Kong con el trial → SSH → Docker → `docker compose up`
→ en la app pones `http://IP:8787` + token → después HTTPS con Caddy.
Tu PC no necesita quedarse encendido: el agente vive en Alibaba.
