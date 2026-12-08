#!/usr/bin/env bash
set -euo pipefail

checkout=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$checkout"
duration=360
wait_for_slot=false
while (($#)); do
    case $1 in
        --wait) wait_for_slot=true ;;
        --duration)
            shift
            duration=${1:-}
            [[ $duration =~ ^[0-9]+$ && $duration -ge 330 ]] || {
                printf 'Duration must be at least 330 seconds.\n' >&2
                exit 2
            }
            ;;
        -h|--help)
            printf 'Usage: %s [--wait] [--duration SECONDS]\n' "$0"
            exit
            ;;
        *) printf 'Usage: %s [--wait] [--duration SECONDS]\n' "$0" >&2; exit 2 ;;
    esac
    shift
done

export MW4_APP_ID=${MW4_APP_ID:-14}
for command in python3 ssh scp; do
    command -v "$command" >/dev/null || { printf '%s is required\n' "$command" >&2; exit 2; }
done

for ((attempt = 0; ; attempt++)); do
    state=$(python3 tools/playtest/launch.py status)
    [[ $state == idle ]] && break
    if ! $wait_for_slot || ((attempt == 12)); then
        printf 'A Fenrir session is active; retry later or use --wait.\n' >&2
        exit 75
    fi
    printf 'Fenrir is busy; retrying in five minutes (%d/12).\n' "$((attempt + 1))" >&2
    sleep 300
done

stamp=$(date -u +%Y%m%dT%H%M%SZ)-$$
artifacts=$checkout/playtest-artifacts/$stamp
remote_root=/home/jeff/mw4/home/playtest/tooling
remote_home=/home/jeff/mw4/home/playtest
remote_run=$remote_home/runs/$stamp
container_run=/home/mw4/playtest/runs/$stamp
mkdir -p "$artifacts"
ssh -o BatchMode=yes g913 "mkdir -p '$remote_root' '$remote_home/runs' && mkdir '$remote_run'"
scp tools/playtest/build-client.sh tools/playtest/client.c tools/playtest/commands/smoke.txt "g913:$remote_root/"
scp tools/playtest/capture_x11.py "g913:$remote_home/"
ssh -o BatchMode=yes g913 \
    "chmod 0755 '$remote_root/build-client.sh' '$remote_home/capture_x11.py' && '$remote_root/build-client.sh' '$remote_root/client'"

session_started=false
session_name=
session_uid=
session_user=
launch_pairing=
pod=
client_pid=

bind_owned_session_once() {
    [[ -n $launch_pairing ]] || return 1
    local sessions fields
    sessions=$(ssh g913 '~/bin/g913-sudo.sh "k3s kubectl get sessions -n house -l direwolf/app=mw4 -o json"')
    fields=$(python3 -c '
import json, sys
pairing = sys.argv[1]
items = [
    item for item in json.load(sys.stdin)["items"]
    if item["metadata"].get("annotations", {}).get("direwolf/pairing") == pairing
]
if len(items) == 1:
    item = items[0]
    print("\t".join((
        item["metadata"]["name"],
        item["metadata"]["uid"],
        item["spec"]["userReference"]["name"],
    )))
' "$launch_pairing" <<< "$sessions")
    [[ -n $fields ]] || return 1
    IFS=$'\t' read -r session_name session_uid session_user <<< "$fields"
    [[ $session_name =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]
    [[ $session_uid =~ ^[0-9a-f-]{36}$ ]]
    [[ $session_user =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]
}

owned_session_delete() {
    [[ -n $session_name && -n $session_uid ]] || return 0
    local current
    current=$(ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl get session '$session_name' -n house -o jsonpath='{.metadata.uid}' 2>/dev/null || true\"")
    if [[ $current == "$session_uid" ]]; then
        body='{"apiVersion":"v1","kind":"DeleteOptions","preconditions":{"uid":"'"$session_uid"'"}}'
        body_base64=$(printf '%s' "$body" | base64 | tr -d '\n')
        [[ $body_base64 =~ ^[A-Za-z0-9+/]+={0,2}$ ]]
        ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl delete --raw '/apis/direwolf.games-on-whales.github.io/v1alpha1/namespaces/house/sessions/$session_name' -f <(printf '%s' '$body_base64' | base64 -d)\""
    elif [[ -n $current ]]; then
        printf 'Refusing to delete replacement Session %s (UID %s).\n' "$session_name" "$current" >&2
        return 1
    fi
    session_started=false
}

cleanup() {
    if [[ -n $client_pid ]] && kill -0 "$client_pid" 2>/dev/null; then
        kill "$client_pid" 2>/dev/null || true
        wait "$client_pid" 2>/dev/null || true
    fi
    if $session_started; then
        [[ -n $session_name ]] || bind_owned_session_once || true
        owned_session_delete || true
    fi
}
trap cleanup EXIT

launch_epoch=$(ssh g913 date +%s)
[[ $launch_epoch =~ ^[0-9]+$ ]]
launch_json=$(python3 tools/playtest/launch.py launch 1920x1080x60)
session_started=true
IFS=$'\t' read -r launch_host launch_url launch_width launch_height launch_fps launch_key launch_key_id launch_pairing < <(
    python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print("\t".join(str(d[k]) for k in ("host","session_url","width","height","fps","rikey","rikeyid","pairing")))' <<< "$launch_json"
)

for _ in {1..60}; do
    bind_owned_session_once && break
    sleep 1
done
[[ -n $session_name ]] || { printf 'Could not bind the launch to one MW4 Session.\n' >&2; exit 1; }

for _ in {1..90}; do
    deployments=$(ssh g913 '~/bin/g913-sudo.sh "k3s kubectl get deployments -n house -l direwolf/app=mw4 -o json"')
    deployment_fields=$(python3 -c '
import json, sys
uid = sys.argv[1]
items = [
    item for item in json.load(sys.stdin)["items"]
    if any(owner.get("kind") == "Session" and owner.get("uid") == uid
           for owner in item["metadata"].get("ownerReferences", []))
]
if len(items) == 1:
    print(items[0]["metadata"]["name"] + "\t" + items[0]["metadata"]["uid"])
' "$session_uid" <<< "$deployments")
    if [[ -n $deployment_fields ]]; then
        IFS=$'\t' read -r deployment deployment_uid <<< "$deployment_fields"
        replicasets=$(ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl get replicasets -n house -l 'direwolf/app=mw4,direwolf/user=$session_user' -o json\"")
        replicaset_uid=$(python3 -c '
import json, sys
uid = sys.argv[1]
items = [
    item for item in json.load(sys.stdin)["items"]
    if any(owner.get("kind") == "Deployment" and owner.get("uid") == uid
           for owner in item["metadata"].get("ownerReferences", []))
]
if len(items) == 1:
    print(items[0]["metadata"]["uid"])
' "$deployment_uid" <<< "$replicasets")
        [[ -n $replicaset_uid ]] || { sleep 1; continue; }
        pods=$(ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl get pods -n house -l 'direwolf/app=mw4,direwolf/user=$session_user' -o json\"")
        pod=$(python3 -c '
import json, sys
uid = sys.argv[1]
items = [
    item for item in json.load(sys.stdin)["items"]
    if item["status"].get("phase") == "Running"
    and any(owner.get("kind") == "ReplicaSet" and owner.get("uid") == uid
            for owner in item["metadata"].get("ownerReferences", []))
]
if len(items) == 1:
    print(items[0]["metadata"]["name"])
' "$replicaset_uid" <<< "$pods")
        [[ -n $pod ]] && break
    fi
    sleep 1
done
[[ -n $pod ]] || { printf 'The owned MW4 Session did not produce one Running pod.\n' >&2; exit 1; }
[[ $pod =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]

remote_timestamps=$remote_run/stream.timestamps
printf '%s %s\n' "$launch_key" "$launch_key_id" | \
    ssh -o BatchMode=yes g913 "$remote_root/client '$launch_host' '$launch_url' '$launch_width' '$launch_height' '$launch_fps' '$duration' '$remote_root/smoke.txt' '$remote_timestamps'" \
    >"$artifacts/client.log" 2>&1 &
client_pid=$!

capture() {
    local label=$1 current
    current=$(ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl get session '$session_name' -n house -o jsonpath='{.metadata.uid}' 2>/dev/null || true\"")
    [[ $current == "$session_uid" ]] || {
        printf 'Owned Session ended before %s capture.\n' "$label" >&2
        return 1
    }
    ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl exec -n house '$pod' -c mw4 -- sh -c 'display=\\\$(cat /home/mw4/.xwayland-display) && setpriv --reuid=1000 --regid=1000 --groups=996 -- python3 /home/mw4/playtest/capture_x11.py \\\"\\\$display\\\" > $container_run/$label.ppm'\""
    scp "g913:$remote_run/$label.ppm" "$artifacts/$label.ppm"
}

sleep 30
capture startup || true
sleep 200
capture post-warmup
sleep 60
capture post-input
wait "$client_pid"
client_pid=

ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl logs -n house '$pod' -c mw4\"" >"$artifacts/runtime.log"
ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl exec -n house '$pod' -c mw4 -- cat /home/mw4/state/cod-mw4-linux/mw4-launch.log\"" >"$artifacts/mw4-launch.log"
log_mtime=$(ssh g913 "~/bin/g913-sudo.sh \"k3s kubectl exec -n house '$pod' -c mw4 -- stat -c %Y /home/mw4/state/cod-mw4-linux/mw4-launch.log\"")
[[ $log_mtime =~ ^[0-9]+$ && $log_mtime -ge $launch_epoch ]]
grep -Eq 'received video=[1-9][0-9]* audio=[1-9][0-9]*' "$artifacts/client.log"
grep -q 'codpatch: ready' "$artifacts/mw4-launch.log"
python3 tools/playtest/compare_frames.py "$artifacts/post-warmup.ppm" "$artifacts/post-input.ppm"
owned_session_delete
printf 'MW4 transport/server-render smoke passed; decoded Moonlight gameplay still requires native-client inspection.\nArtifacts: %s\n' "$artifacts"
