FROM node:22-bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    curl \
    ca-certificates \
    python3 \
    python3-pip \
    unzip \
    ripgrep \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY package*.json ./
RUN npm install

COPY tsconfig.json ./
COPY src ./src
RUN npm run build

RUN mkdir -p /workspace

ENV PORT=8787
ENV WORKSPACE_ROOT=/workspace
ENV NODE_ENV=production

EXPOSE 8787

CMD ["node", "dist/index.js"]
