#!/usr/bin/env bash
# Prints the machine's CPU use once a second until stopped: epoch seconds, busy share of
# all CPUs in percent, number of CPUs. Run on the system under test during a load test;
# tools/report.py turns it into CPU time per turn.
n=$(nproc)
read -r _ u ni s id io irq sirq st _ < /proc/stat
prev_busy=$((u + ni + s + irq + sirq + st)); prev_total=$((prev_busy + id + io))
while sleep 1; do
  read -r _ u ni s id io irq sirq st _ < /proc/stat
  busy=$((u + ni + s + irq + sirq + st)); total=$((busy + id + io))
  db=$((busy - prev_busy)); dt=$((total - prev_total))
  (( dt > 0 )) && printf '%s %s %s\n' "$(date +%s)" "$(awk -v b="$db" -v t="$dt" 'BEGIN{printf "%.1f", 100*b/t}')" "$n"
  prev_busy=$busy; prev_total=$total
done
