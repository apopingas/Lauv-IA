<div align="center">

# Lauv AI

**Tu asistente Multi-IA nativo para iOS con diseño Liquid Glass, Skills compatibles con Claude, Artifacts HTML en vivo y Agente Autónomo.**

[![Build IPA](https://github.com/apopingas/Lauv-IA/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/apopingas/Lauv-IA/actions/workflows/build-ipa.yml)
[![GitHub Pages](https://img.shields.io/badge/Web-GitHub%20Pages-0A84FF?style=flat-square)](https://apopingas.github.io/Lauv-IA/)
[![iOS 17+](https://img.shields.io/badge/iOS-17.0%2B-black?style=flat-square&logo=apple)](https://github.com/apopingas/Lauv-IA/releases)
[![Swift 5](https://img.shields.io/badge/Swift-5.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://github.com/apopingas/Lauv-IA)

[🌐 Ver página oficial](https://apopingas.github.io/Lauv-IA/) · [📦 Descargar IPA](https://github.com/apopingas/Lauv-IA/releases) · [⚙️ Agent Runner](./agent-runner/README.md)

</div>

---

## ✨ Características principales

- **Multi-IA con tema dinámico:** Cambia al instante entre **Orion (Gemini)** *(azul)*, **NVIDIA NIM** *(verde)* y **Groq** *(monocromo)*; toda la interfaz Liquid Glass adapta sus colores automáticamente al proveedor activo.
- **Skills compatibles con Claude (`SKILL.md`):** Instala, edita, activa o importa skills `.md` y `.zip` desde Ajustes. Lauv carga el índice bajo demanda, lee las instrucciones completas con `read_skill` y puede aprender nuevas habilidades con `save_skill`.
- **Zona de Artifacts + Visor HTML nativo:** Cuando Lauv genera páginas web interactivas (`HTML/CSS/JS`), diagramas `SVG`, documentos Markdown o código, aparecen como **tarjetas interactivas en el chat** y se abren dentro de la app con un visor nativo (`WKWebView`), además de guardarse en la pestaña **Artifacts y Workspace**.
- **Conexiones OAuth directas desde el iPhone (sin backend):**
  - **GitHub (Device Flow):** Vincula tu cuenta con un código rápido y Safari, lee archivos, crea ramas (`github_create_branch`), haz commits (`github_write_file`) y abre Pull Requests (`github_create_pull_request`).
  - **Google Drive (OAuth 2.0 + PKCE):** Autenticación nativa con `ASWebAuthenticationSession`, tokens guardados en iOS Keychain con renovación automática, descarga de `.zip` al workspace y subida de archivos editados.
- **Workspace local y archivos `.zip`:** Adjunta o descarga `.zip` por URL o Drive, descomprime en el dispositivo, lee, edita y vuelve a comprimir para dejarlo listo en GitHub o Drive.
- **Agente Autónomo Remoto (`/agent-runner`):** Conecta opcionalmente un servidor Docker en Node.js/TypeScript para ejecutar terminal bash, clonar repos, instalar dependencias, correr pruebas en vivo por **SSE** y enviar instrucciones en cola mientras trabaja.
- **Orión Live + Creación de imágenes + Dictado:** Conversación por voz en tiempo real con Gemini Live API, cámara en vivo, generación de imágenes y exportación a **PDF / Word (`.docx`)**.
- **Errores humanos y claros:** Mensajes naturales cuando un proveedor alcanza cuota o falla, con una flecha discreta **`Detalle`** para ver el error técnico real solo si lo necesitas.

---

## 📁 Estructura del repositorio

```text
Lauv-IA/
├── Sources/                     # App iOS en Swift / SwiftUI (iOS 17+)
│   ├── Models/                  # ChatMessage, SettingsStore, SkillStore, ArtifactStore
│   ├── Services/                # AIService, AgentTools, GitHubAuthService, GoogleDriveAuthService, RunnerClient
│   ├── Utilities/               # WorkspaceManager (ZIP/Unzip), Export (PDF/DOCX), LiquidGlass
│   ├── ViewModels/              # ChatViewModel
│   └── Views/                   # Chat, ArtifactsZoneView, Settings, IntegrationsSettingsView, SkillsView
├── agent-runner/                # Backend opcional en Node.js + TypeScript + Docker (SSE + Sandbox)
├── docs/                        # Landing page publicada en GitHub Pages
├── project.yml                  # Configuración XcodeGen
└── .github/workflows/           # CI automático para compilar LauvAI.ipa y publicar GitHub Pages
```

---

## 🚀 Instalación del `.ipa`

1. Ve a [**Releases**](https://github.com/apopingas/Lauv-IA/releases) o a la última ejecución de [**Build IPA**](https://github.com/apopingas/Lauv-IA/actions/workflows/build-ipa.yml).
2. Descarga `LauvAI.ipa`.
3. Instálalo en tu iPhone con **AltStore**, **SideStore**, **Sideloadly** o **TrollStore**.

---

## 🛠️ Compilar desde código fuente

```bash
brew install xcodegen
xcodegen generate
open LauvAI.xcodeproj
```

Para desplegar el **Agent Runner** remoto en Docker: consulta [`agent-runner/README.md`](./agent-runner/README.md).
