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
#                                               one load test: CPU sampling on the SUT,
#                                               run.sh on the load generator, results
#                                               copied to results/LABEL here
#   cloud/gcp/rig.sh down                       delete every VM and the firewall rule
#
# Environment: PROJECT (required), ZONE [europe-west3-a], NETWORK [default],
# PREFIX [wfb], USE_IAP [0] (1: SSH through Identity-Aware Proxy, for networks that admit
# SSH only from Google's IAP range), MOCK_MACHINE [e2-standard-4],
# LOADGEN_MACHINE [e2-standard-16], SUT_MACHINE [n2-custom-16-32768],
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
G=(gcloud --project="$PROJECT" --quiet)
IAP=(); [[ "${USE_IAP:-0}" == 1 ]] && IAP=(--tunnel-through-iap)

vm() {  # NAME MACHINE
  "${G[@]}" compute instances create "$1" --zone="$ZONE" --machine-type="$2" --network="$NETWORK" \
    --image-family="${IMAGE_FAMILY:-ubuntu-2404-lts-amd64}" --image-project=ubuntu-os-cloud \
    --boot-disk-size="${DISK_GB:-50}GB" --boot-disk-type=pd-ssd \
    --tags="$PREFIX" --labels="bench=$PREFIX" \
    --metadata-from-file=startup-script="$HERE/startup.sh"
}
ssh_vm() { local name="$1"; shift; "${G[@]}" compute ssh "$name" --zone="$ZONE" "${IAP[@]}" --command="$*"; }
ip_of() { "${G[@]}" compute instances describe "$1" --zone="$ZONE" --format='value(networkInterfaces[0].networkIP)'; }

# Everything runs inside main, called on the last line: bash then reads the whole file
# before it starts, so editing this script cannot disturb a run that is in progress.
main() {
cmd="${1:-}"; shift || true
case "$cmd" in
  up)
    "${G[@]}" compute firewall-rules describe "${PREFIX}-internal" >/dev/null 2>&1 \
      || "${G[@]}" compute firewall-rules create "${PREFIX}-internal" --network="$NETWORK" \
        --direction=INGRESS --source-tags="$PREFIX" --target-tags="$PREFIX" \
        --allow=tcp:80,tcp:5005,tcp:5678,tcp:7070,tcp:11434,tcp:18789-18799 \
        --description="workflow benchmark: rig VMs to each other"
    vm "$MOCK_VM" "${MOCK_MACHINE:-e2-standard-4}"
    vm "$LOADGEN_VM" "${LOADGEN_MACHINE:-e2-standard-16}"
    ;;
  sut) vm "$1" "${2:-${SUT_MACHINE:-n2-custom-16-32768}}" ;;
  wait)
    for name in "$@"; do
      for _ in $(seq 1 60); do
        "${G[@]}" compute instances get-serial-port-output "$name" --zone="$ZONE" 2>/dev/null | grep -q "BENCH_READY" \
          && { echo "$name ready"; continue 2; }
        sleep 10
      done
      echo "$name: not ready after 10 minutes" >&2; exit 1
    done
    ;;
  push)
    for name in "$@"; do
      tar -C "$REPO" --exclude=.git --exclude=results --exclude='platforms/rasa/project/models' -czf - . \
        | "${G[@]}" compute ssh "$name" --zone="$ZONE" "${IAP[@]}" --command='rm -rf ~/bench && mkdir -p ~/bench && tar -xzf - -C ~/bench'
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
    # A PID file, not pkill -f: the pattern would also match this SSH session's own shell.
    stop_sampler='[ -s /tmp/sample-cpu.pid ] && kill $(cat /tmp/sample-cpu.pid) 2>/dev/null; rm -f /tmp/sample-cpu.pid'
    ssh_vm "$sut" "$stop_sampler; nohup bash ~/bench/tools/sample-cpu.sh > /tmp/cpu-$label.log 2>&1 < /dev/null & echo \$! > /tmp/sample-cpu.pid"
    ssh_vm "$LOADGEN_VM" "cd ~/bench && env ${vars[*]:-} MOCK_URL=http://${mock_ip}:11434 ./run.sh '$label' '$platform' '$base'" || true
    ssh_vm "$sut" "$stop_sampler"
    mkdir -p "$REPO/results/$label"
    ssh_vm "$LOADGEN_VM" "tar -C ~/bench/results -czf - '$label'" | tar -xzf - -C "$REPO/results"
    ssh_vm "$sut" "cat /tmp/cpu-$label.log" > "$REPO/results/$label/cpu.log"
    python3 -I "$REPO/tools/report.py" "$REPO/results/$label"
    ;;
  down)
    names=$("${G[@]}" compute instances list --filter="labels.bench=$PREFIX" --format='value(name,zone.basename())')
    while read -r name zone; do
      [[ -n "$name" ]] && "${G[@]}" compute instances delete "$name" --zone="$zone" --delete-disks=all &
    done <<<"$names"
    wait
    "${G[@]}" compute firewall-rules delete "${PREFIX}-internal" 2>/dev/null || true
    "${G[@]}" compute instances list --filter="labels.bench=$PREFIX" --format='value(name)'
    ;;
  *) sed -n '2,24p' "$0"; exit 1 ;;
esac
}

main "$@"; exit
