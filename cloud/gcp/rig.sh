#!/usr/bin/env bash
# The benchmark rig on Google Cloud: a mock VM, a load-generator VM, and one VM per system
# under test (SUT), all in one zone and network. Every VM carries the label
# bench=$PREFIX, so `down` finds and deletes all of them.
#
#   cloud/gcp/rig.sh up                         firewall rule + mock VM + load generator
#   cloud/gcp/rig.sh sut NAME [MACHINE]         a VM for one platform
#   cloud/gcp/rig.sh wait NAME...               until the VMs' startup scripts are done
#   cloud/gcp/rig.sh push NAME...               copy this repository to NAME:~/bench
#   cloud/gcp/rig.sh mock [ENV=VALUE...]        build and (re)start the mock on the mock VM
#   cloud/gcp/rig.sh ssh NAME 'command'         run a command on a VM
#   cloud/gcp/rig.sh ip NAME                    a VM's internal IP
#   cloud/gcp/rig.sh run LABEL PLATFORM SUT [PORT] [VAR=VALUE...]
#                                               one load test: CPU sampling on all three
#                                               VMs (per container on the SUT), a snapshot
#                                               of each VM's environment, run.sh on the
#                                               load generator, results copied to
#                                               results/LABEL here, and a line in
#                                               results/runs.log whatever the outcome
#   cloud/gcp/rig.sh down                       delete every VM and the firewall rule
#
# Environment: PROJECT (required), ZONE [europe-west3-a], NETWORK [default],
# PREFIX [wfb], USE_IAP [0] (1: SSH through Identity-Aware Proxy, for networks that admit
# SSH only from Google's IAP range), MOCK_MACHINE [e2-standard-4],
# LOADGEN_MACHINE [e2-standard-16], SUT_MACHINE [n2-custom-16-32768],
# SUT_CPU_PLATFORM [Intel Ice Lake] (the minimum CPU platform of SUT VMs, so that every
# platform runs on the same CPU generation; empty: let Google choose),
# IMAGE_FAMILY [ubuntu-2404-lts-amd64], DISK_GB [50].
#
# The firewall rule admits the rig's VMs to each other on the platforms' ports only; it
# opens nothing to the internet. SSH has to be allowed by the network already.
set -euo pipefail
: "${PROJECT:?set PROJECT to your Google Cloud project}"
ZONE="${ZONE:-europe-west3-a}"
NETWORK="${NETWORK:-default}"
PREFIX="${PREFIX:-wfb}"
MOCK_VM="${PREFIX}-mock"
LOADGEN_VM="${PREFIX}-loadgen"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# gcloud's output always goes through pipes: some installs (the snap package) cannot write
# to a file handed to them as stdout or stderr, and exit with 120 without a word.
gc() { gcloud --project="$PROJECT" --quiet "$@" 2> >(cat >&2) | cat; }
IAP=(); [[ "${USE_IAP:-0}" == 1 ]] && IAP=(--tunnel-through-iap)

vm() {  # NAME MACHINE [MIN_CPU_PLATFORM]
  local cpu=(); [[ -n "${3:-}" ]] && cpu=(--min-cpu-platform="$3")
  gc compute instances create "$1" --zone="$ZONE" --machine-type="$2" --network="$NETWORK" \
    --image-family="${IMAGE_FAMILY:-ubuntu-2404-lts-amd64}" --image-project=ubuntu-os-cloud \
    --boot-disk-size="${DISK_GB:-50}GB" --boot-disk-type=pd-ssd "${cpu[@]}" \
    --tags="$PREFIX" --labels="bench=$PREFIX" \
    --metadata-from-file=startup-script="$HERE/startup.sh"
}
ssh_vm() { local name="$1"; shift; gc compute ssh "$name" --zone="$ZONE" "${IAP[@]}" --command="$*"; }
ip_of() { gc compute instances describe "$1" --zone="$ZONE" --format='value(networkInterfaces[0].networkIP)'; }
# Copies the measurement scripts to /tmp/bench-tools on a VM, so that a run always uses
# this checkout's version, whatever was pushed to the VM earlier.
tools_to() {
  tar -C "$REPO/tools" -czf - sample-cpu.sh sample-containers.sh env-snapshot.sh \
    | ssh_vm "$1" 'mkdir -p /tmp/bench-tools && tar -xzf - -C /tmp/bench-tools'
}

# Everything runs inside main, called on the last line: bash then reads the whole file
# before it starts, so editing this script cannot disturb a run that is in progress.
main() {
cmd="${1:-}"; shift || true
case "$cmd" in
  up)
    gc compute firewall-rules describe "${PREFIX}-internal" >/dev/null 2>&1 \
      || gc compute firewall-rules create "${PREFIX}-internal" --network="$NETWORK" \
        --direction=INGRESS --source-tags="$PREFIX" --target-tags="$PREFIX" \
        --allow=tcp:80,tcp:5005,tcp:5678,tcp:7070,tcp:11434,tcp:18789-18799 \
        --description="workflow benchmark: rig VMs to each other"
    vm "$MOCK_VM" "${MOCK_MACHINE:-e2-standard-4}"
    vm "$LOADGEN_VM" "${LOADGEN_MACHINE:-e2-standard-16}"
    ;;
  sut) vm "$1" "${2:-${SUT_MACHINE:-n2-custom-16-32768}}" "${SUT_CPU_PLATFORM-Intel Ice Lake}" ;;
  wait)
    for name in "$@"; do
      for _ in $(seq 1 60); do
        gc compute instances get-serial-port-output "$name" --zone="$ZONE" 2>/dev/null | grep -q "BENCH_READY" \
          && { echo "$name ready"; continue 2; }
        sleep 10
      done
      echo "$name: not ready after 10 minutes" >&2; exit 1
    done
    ;;
  push)
    # BENCH_VERSION: which commit of this repository the VMs run, and whether it had
    # uncommitted changes (a hash of the diff, so two dirty states can be told apart).
    { git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unknown
      d=$(git -C "$REPO" diff HEAD -- . ':!results' 2>/dev/null | sha256sum | cut -c1-12)
      git -C "$REPO" diff --quiet HEAD -- . ':!results' 2>/dev/null && echo clean || echo "dirty $d"
    } > "$REPO/BENCH_VERSION"
    for name in "$@"; do
      tar -C "$REPO" --exclude=.git --exclude=results --exclude=.idea --exclude='platforms/rasa/project/models' -czf - . \
        | gc compute ssh "$name" --zone="$ZONE" "${IAP[@]}" --command='rm -rf ~/bench && mkdir -p ~/bench && tar -xzf - -C ~/bench'
      echo "pushed to $name"
    done
    ;;
  mock)
    envs=""; for kv in "$@"; do envs+=" -e $kv"; done
    ssh_vm "$MOCK_VM" "cd ~/bench && sudo docker build -q -f mock/Dockerfile -t workflow-mock . >/dev/null \
      && (sudo docker rm -f workflow-mock >/dev/null 2>&1 || true) \
      && sudo docker run -d --name workflow-mock --restart unless-stopped --network host --ulimit nofile=1048576:1048576 $envs workflow-mock >/dev/null \
      && sleep 1 && curl -s localhost:11434/healthz && echo ' mock up'"
    ;;
  ssh) name="$1"; shift; ssh_vm "$name" "$@" ;;
  ip) ip_of "$1" ;;
  run)
    label="$1" platform="$2" sut="$3"; shift 3
    port=""; [[ "${1:-}" =~ ^[0-9]+$ ]] && { port="$1"; shift; }
    sut_ip=$(ip_of "$sut"); mock_ip=$(ip_of "$MOCK_VM")
    case "$platform" in
      eddi) port="${port:-7070}" ;; dify) port="${port:-80}" ;; n8n) port="${port:-5678}" ;;
      rasa) port="${port:-5005}" ;; openclaw) port="${port:-18789}" ;;
    esac
    base="http://${sut_ip}:${port}"
    # BASE_PORTS=18789,18790,...: several servers on the SUT (one OpenClaw gateway each)
    vars=()
    for kv in "$@"; do
      if [[ "$kv" == BASE_PORTS=* ]]; then
        base=$(tr ',' '\n' <<<"${kv#BASE_PORTS=}" | sed "s|^|http://${sut_ip}:|" | paste -sd,)
      else vars+=("$kv"); fi
    done
    out="$REPO/results/$label"
    NOTICE="^Using private SSH key"   # gcloud says this on every ssh
    [[ -e "$out" ]] && { echo "results/$label exists already: pick a new label" >&2; exit 1; }
    mkdir -p "$out"
    # PID files, not pkill -f: the pattern would also match this SSH session's own shell.
    stop='for f in /tmp/bench-tools/*.pid; do [ -s "$f" ] && kill $(cat "$f") 2>/dev/null; rm -f "$f"; done; true'
    start() {  # VM SCRIPT LOG
      ssh_vm "$1" "nohup bash /tmp/bench-tools/$2 > /tmp/bench-tools/$3 2>&1 < /dev/null & echo \$! > /tmp/bench-tools/$3.pid"
    }
    for v in "$sut" "$MOCK_VM" "$LOADGEN_VM"; do tools_to "$v"; ssh_vm "$v" "$stop"; done
    ssh_vm "$sut" "bash /tmp/bench-tools/env-snapshot.sh" 2>&1 | grep -v "$NOTICE" > "$out/sut-env.txt" || true
    ssh_vm "$MOCK_VM" "bash /tmp/bench-tools/env-snapshot.sh" 2>&1 | grep -v "$NOTICE" > "$out/mock-env.txt" || true
    ssh_vm "$LOADGEN_VM" "bash /tmp/bench-tools/env-snapshot.sh; cat ~/bench/BENCH_VERSION 2>/dev/null | sed 's/^/bench /'" 2>&1 | grep -v "$NOTICE" > "$out/loadgen-env.txt" || true
    start "$sut" sample-cpu.sh cpu.log
    start "$sut" sample-containers.sh containers.log
    start "$MOCK_VM" sample-cpu.sh mock-cpu.log
    start "$LOADGEN_VM" sample-cpu.sh loadgen-cpu.log
    began=$(date -u +%FT%TZ)
    rc=0
    ssh_vm "$LOADGEN_VM" "cd ~/bench && env ${vars[*]:-} MOCK_URL=http://${mock_ip}:11434 ./run.sh '$label' '$platform' '$base'" || rc=$?
    for v in "$sut" "$MOCK_VM" "$LOADGEN_VM"; do ssh_vm "$v" "$stop" || true; done
    ssh_vm "$LOADGEN_VM" "tar -C ~/bench/results -czf - '$label'" | tar -xzf - -C "$REPO/results" || true
    ssh_vm "$sut" "cat /tmp/bench-tools/cpu.log" > "$out/cpu.log" || true
    ssh_vm "$sut" "cat /tmp/bench-tools/containers.log" > "$out/containers.log" || true
    ssh_vm "$MOCK_VM" "cat /tmp/bench-tools/mock-cpu.log" > "$out/mock-cpu.log" || true
    ssh_vm "$LOADGEN_VM" "cat /tmp/bench-tools/loadgen-cpu.log" > "$out/loadgen-cpu.log" || true
    # Every run goes into the log, failed ones too; keys and tokens do not.
    shown=$(printf '%s ' "${vars[@]:-}" | sed -E 's/((APP_KEY|TOKEN|PASSWORD|PW)=)[^ ]*/\1***/g')
    printf '%s\t%s\t%s\t%s\texit=%s\t%s\n' "$began" "$label" "$platform" "$sut" "$rc" "$shown" >> "$REPO/results/runs.log"
    python3 -I "$REPO/tools/report.py" "$out" || true
    exit "$rc"
    ;;
  down)
    names=$(gc compute instances list --filter="labels.bench=$PREFIX" --format='value(name,zone.basename())')
    while read -r name zone; do
      [[ -n "$name" ]] && gc compute instances delete "$name" --zone="$zone" --delete-disks=all &
    done <<<"$names"
    wait
    gc compute firewall-rules delete "${PREFIX}-internal" 2>/dev/null || true
    gc compute instances list --filter="labels.bench=$PREFIX" --format='value(name)'
    ;;
  *) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 1 ;;
esac
}

main "$@"; exit
