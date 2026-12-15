#!/bin/bash
# Startup script of every benchmark VM: Docker (with compose v2 from Docker's repository;
# Dify needs compose 2.35+), jq, and kernel limits for tens of thousands of connections.
# Prints BENCH_READY to the serial console when done (rig.sh wait looks for it).
set -euo pipefail
exec > >(tee -a /var/log/bench-startup.log) 2>&1
echo "== $(date -u +%FT%TZ) bench startup"

cat > /etc/sysctl.d/90-bench.conf <<'EOF'
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.ipv4.ip_local_port_range = 1024 65000
net.ipv4.tcp_tw_reuse = 1
fs.file-max = 4194304
fs.nr_open = 4194304
EOF
# Only this file: `sysctl --system` would also re-apply the image's own files, and on GCE
# one of them switches IP forwarding off, which cuts Docker's containers off the network.
sysctl -q -p /etc/sysctl.d/90-bench.conf

if ! command -v docker >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl jq git python3 >/dev/null
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
mkdir -p /etc/systemd/system/docker.service.d
cat > /etc/systemd/system/docker.service.d/limits.conf <<'EOF'
[Service]
LimitNOFILE=1048576
EOF
systemctl daemon-reload
systemctl enable --now docker
systemctl restart docker
docker compose version
echo "BENCH_READY $(hostname)" | tee /dev/console
