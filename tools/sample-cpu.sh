#!/usr/bin/env bash
# Prints the machine's CPU use once a second until stopped. Columns:
#   epoch seconds, busy share of all CPUs in percent, number of CPUs,
#   I/O wait in percent, steal in percent, memory in use in MB (MemTotal - MemAvailable).
# "Busy" is user+nice+system+irq+softirq+steal, as in the first published runs; I/O wait
# counts as idle there, so it is reported on its own, as is steal (time the hypervisor
# gave to another VM). Run on a VM during a load test; tools/report.py turns it into CPU
# time per turn and per load level.
n=$(nproc)
read -r _ u ni s id io irq sirq st _ < /proc/stat
pb=$((u + ni + s + irq + sirq + st)); pt=$((pb + id + io)); pio=$io; pst=$st
while sleep 1; do
  read -r _ u ni s id io irq sirq st _ < /proc/stat
  b=$((u + ni + s + irq + sirq + st)); t=$((b + id + io))
  if (( t > pt )); then
    mem=$(awk '/^MemTotal:/{m=$2} /^MemAvailable:/{a=$2} END{printf "%d", (m-a)/1024}' /proc/meminfo)
    awk -v e="$(date +%s)" -v n="$n" -v b=$((b - pb)) -v t=$((t - pt)) -v io=$((io - pio)) -v st=$((st - pst)) -v m="$mem" \
      'BEGIN{printf "%s %.1f %s %.1f %.1f %s\n", e, 100*b/t, n, 100*io/t, 100*st/t, m}'
  fi
  pb=$b; pt=$t; pio=$io; pst=$st
done
