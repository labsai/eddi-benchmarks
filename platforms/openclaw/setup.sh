#!/usr/bin/env bash
# OpenClaw gateway(s) with the OpenAI-compatible HTTP endpoint on, token auth, and one agent
# whose model is the mock. OpenClaw keeps each conversation on the server: a request's
# `user` field picks the session, and the client sends only the new message.
#
# The tool: OpenClaw has no "custom HTTP tool" in configuration, but its built-in web_fetch
# tool can call the order endpoint (the mock asks for it with the order URL). web_fetch
# refuses private addresses by default; the SSRF policy below allows exactly the mock's
# address. The tool profile is "minimal" plus web_fetch, with Tool Search off, so the model
# is offered web_fetch directly. Skills, bootstrap files, memory and compaction are off.
#
#   bash setup.sh MOCK_IP [N] [DIR]
#     N = 1 (default): one gateway on :18789 with OpenClaw's default concurrency
#     N > 1: N gateways on :18789.., each with its own state directory (OpenClaw scales by
#            one gateway per state volume), maxConcurrent 1024; the client pins each user
#            to one gateway (k6: BASE_URL with all N, comma-separated)
#
# MOCK_IP must be the address the gateways reach the mock at (an IP literal: the SSRF
# allow-list matches it exactly). Every run starts from empty state. The gateway token is
# written to DIR/token (default DIR /opt/openclaw); it grants full operator access.
# Environment: OPENCLAW_VERSION [2026.12.12], OPENCLAW_BIND [0.0.0.0].
set -euo pipefail
MOCK_IP="${1:?MOCK_IP}"; N="${2:-1}"; DIR="${3:-/opt/openclaw}"
VER="${OPENCLAW_VERSION:-2026.12.12}"; IMG="ghcr.io/openclaw/openclaw:${VER}"
BIND="${OPENCLAW_BIND:-0.0.0.0}"
mkdir -p "$DIR" && cd "$DIR"
[[ -s token ]] || { umask 077; head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' > token; }
docker image inspect "$IMG" >/dev/null 2>&1 || docker pull -q "$IMG" >/dev/null

# A running gateway holds a lock on its state: stop every gateway before touching state.
docker ps -aq --filter 'name=^openclaw-' | xargs -r docker rm -f >/dev/null
rm -rf "$DIR"/state-*

MAXC=""; (( N > 1 )) && MAXC='"maxConcurrent": 1024,'
for i in $(seq 0 $((N - 1))); do
  st="$DIR/state-$i"; mkdir -p "$st/workspace"
  cat > "$st/openclaw.json" <<EOF
{
  "gateway": {
    "mode": "local", "port": 18789, "bind": "lan",
    "auth": { "mode": "token" },
    "http": { "endpoints": { "chatCompletions": { "enabled": true } } }
  },
  "models": { "mode": "merge", "providers": { "mock": {
    "baseUrl": "http://${MOCK_IP}:11434/v1", "apiKey": "not-needed", "api": "openai-completions",
    "request": { "allowPrivateNetwork": true },
    "models": [{ "id": "mock-1", "name": "Mock", "reasoning": false, "input": ["text"],
      "contextWindow": 32768, "maxTokens": 1024,
      "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
      "compat": { "supportsTools": true } }] } } },
  "agents": {
    "defaults": {
      "model": { "primary": "mock/mock-1", "fallbacks": [] },
      ${MAXC}
      "sandbox": { "mode": "off" },
      "skipBootstrap": true,
      "compaction": { "enabled": false }
    }
  },
  "tools": {
    "profile": "minimal",
    "alsoAllow": ["web_fetch"],
    "deny": ["session_status", "gateway"],
    "toolSearch": false,
    "web": { "fetch": { "cacheTtlMinutes": 0, "ssrfPolicy": { "allowedHostnames": ["${MOCK_IP}"] } } }
  },
  "plugins": { "entries": {
    "active-memory": { "enabled": false },
    "memory-core": { "config": { "dreaming": { "enabled": false } } } } }
}
EOF
  chown -R 1000:1000 "$st" 2>/dev/null || true
  if [[ $i -eq 0 ]]; then
    out=$(docker run --rm -e HOME=/home/node -v "$st:/home/node/.openclaw" "$IMG" node dist/index.js config validate 2>&1 | tail -n 5)
    echo "$out"
    grep -q '^Config valid' <<<"$out" || { echo "config invalid" >&2; exit 1; }
  fi
  docker run -d --name "openclaw-$i" --init --restart unless-stopped -p "${BIND}:$((18789 + i)):18789" \
    -e HOME=/home/node -e OPENCLAW_GATEWAY_TOKEN="$(cat token)" \
    -v "$st:/home/node/.openclaw" "$IMG" \
    node dist/index.js gateway --bind lan --port 18789 >/dev/null
done

for i in $(seq 0 $((N - 1))); do
  p=$((18789 + i))
  for _ in $(seq 1 60); do curl -sf -o /dev/null "localhost:$p/readyz" && break; sleep 3; done
  echo "gateway :$p $(curl -s -o /dev/null -w '%{http_code}' "localhost:$p/readyz")"
done
echo "openclaw ${VER}: ${N} gateway(s); token in ${DIR}/token"
