#!/usr/bin/env bash
# Prints every Docker container's CPU time and memory every INTERVAL seconds (5) until
# stopped. Columns:
#   epoch seconds, container name, CPU microseconds used since the container started,
#   memory in bytes (cgroup memory.current, page cache included), anonymous memory in bytes
#   (memory.stat "anon": roughly the processes' own memory).
# It reads the cgroup v2 files directly, which costs far less than `docker stats`.
# tools/report.py turns the counters into cores per container for each load level.
DOCKER=(docker); docker info >/dev/null 2>&1 || DOCKER=(sudo -n docker)
INTERVAL="${INTERVAL:-5}"
declare -A names
refresh() {
  names=()
  while read -r id name; do names[$id]=$name; done < <("${DOCKER[@]}" ps --no-trunc --format '{{.ID}} {{.Names}}')
}
cg() {  # the container's cgroup directory: systemd driver first, then cgroupfs
  local d
  for d in "/sys/fs/cgroup/system.slice/docker-$1.scope" "/sys/fs/cgroup/docker/$1"; do
    [[ -r "$d/cpu.stat" ]] && { echo "$d"; return; }
  done
}
refresh
i=0
while :; do
  now=$(date +%s)
  for id in "${!names[@]}"; do
    d=$(cg "$id"); [[ -n "$d" ]] || continue
    usec=$(awk '$1=="usage_usec"{print $2}' "$d/cpu.stat")
    mem=$(cat "$d/memory.current" 2>/dev/null || echo 0)
    anon=$(awk '$1=="anon"{print $2}' "$d/memory.stat" 2>/dev/null)
    printf '%s %s %s %s %s\n' "$now" "${names[$id]}" "$usec" "$mem" "${anon:-0}"
  done
  sleep "$INTERVAL"
  (( ++i % 12 == 0 )) && refresh   # containers that (re)started since
done
