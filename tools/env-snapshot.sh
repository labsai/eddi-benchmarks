#!/usr/bin/env bash
# What a VM was, for the record: machine type, CPU platform and zone (from the GCE metadata
# server, empty elsewhere), CPU model, CPUs, memory, kernel, OS, Docker, and every running
# container with its image and the image's digest.
md() { curl -sf -m 2 -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/$1" 2>/dev/null; }
echo "date $(date -u +%FT%TZ)"
echo "host $(hostname)"
echo "machine_type $(md machine-type | sed 's|.*/||')"
echo "cpu_platform $(md cpu-platform)"
echo "zone $(md zone | sed 's|.*/||')"
echo "cpu_model $(lscpu | sed -n 's/^Model name: *//p')"
echo "cpus $(nproc)"
echo "threads_per_core $(lscpu | sed -n 's/^Thread(s) per core: *//p')"
echo "mem_total_mb $(free -m | awk '/^Mem:/{print $2}')"
echo "kernel $(uname -r)"
echo "os $(. /etc/os-release && echo "$PRETTY_NAME")"
DOCKER=(docker); docker info >/dev/null 2>&1 || DOCKER=(sudo -n docker)
echo "docker $("${DOCKER[@]}" version --format '{{.Server.Version}}' 2>/dev/null)"
echo "compose $("${DOCKER[@]}" compose version --short 2>/dev/null)"
echo "containers:"
"${DOCKER[@]}" ps --format '{{.Names}}' | sort | while read -r c; do
  img=$("${DOCKER[@]}" inspect -f '{{.Config.Image}}' "$c")
  id=$("${DOCKER[@]}" inspect -f '{{.Image}}' "$c")
  digest=$("${DOCKER[@]}" image inspect -f '{{join .RepoDigests ","}}' "$id" 2>/dev/null)
  echo "  $c $img ${digest:-$id}"
done
