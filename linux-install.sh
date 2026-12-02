#!/usr/bin/env bash
set -Eeuo pipefail
bundle_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project=/opt/docker/rustdesk-server
if [[ "$(id -u)" != 0 ]]; then echo 'Run as root via the Windows deployment script.' >&2; exit 1; fi
if [[ -e "$project" && ! -e "$project/tutorial-owner.txt" ]]; then echo 'An existing project directory was preserved. Use its original maintenance files.' >&2; exit 1; fi
source /etc/os-release
[[ "${ID}" == ubuntu && "${VERSION_ID}" == 24.04 ]] || { echo 'This package targets Ubuntu 24.04 x64 only.' >&2; exit 1; }
[[ "$(uname -m)" == x86_64 ]] || { echo 'x64 Linux is required.' >&2; exit 1; }
if [[ "$(ps -p 1 -o comm=)" != systemd ]]; then
    if ! grep -Eq '^\s*systemd\s*=\s*true(\s|[#;]|$)' /etc/wsl.conf 2>/dev/null; then
        if [[ -e /etc/wsl.conf ]]; then cp -p /etc/wsl.conf "/etc/wsl.conf.before-rustdesk-$(date +%Y%m%d_%H%M%S)"; fi
        if grep -Eq '^\s*\[boot\]\s*([#;].*)?$' /etc/wsl.conf 2>/dev/null; then
            if grep -Eq '^\s*systemd\s*=' /etc/wsl.conf; then sed -i -E 's/^\s*systemd\s*=.*/systemd=true/' /etc/wsl.conf
            else sed -i -E '/^[[:space:]]*\[boot\][[:space:]]*([#;].*)?$/a systemd=true' /etc/wsl.conf; fi
        else printf '\n[boot]\nsystemd=true\n' >> /etc/wsl.conf; fi
    fi
    echo 'Enabled systemd. Save all WSL work, run wsl --shutdown manually, then rerun 02.' >&2
    exit 42
fi
command -v python3 >/dev/null || { echo 'python3 is missing; install it with apt before rerunning.' >&2; exit 1; }
server_host="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["server_host"])' "$bundle_dir/setup-config.json")"
proxy="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["proxy"])' "$bundle_dir/setup-config.json")"
python3 - "$server_host" <<'PY'
import ipaddress,re,sys
host=sys.argv[1]
if re.fullmatch(r'[0-9.]+',host):
    try:
        addr=ipaddress.IPv4Address(host)
    except ValueError:
        raise SystemExit('Invalid IPv4 address.')
    if not addr.is_global:
        raise SystemExit('Use the router WAN public IPv4, not a private/CGNAT/proxy address.')
else:
    labels=host.split('.')
    if len(labels) < 2 or labels[-1].isdigit() or not all(re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?',label) for label in labels):
        raise SystemExit('Invalid DNS hostname.')
PY
if [[ -n "$proxy" ]]; then
    export http_proxy="$proxy" https_proxy="$proxy" HTTP_PROXY="$proxy" HTTPS_PROXY="$proxy"
    export no_proxy='localhost,127.0.0.1,::1' NO_PROXY='localhost,127.0.0.1,::1'
fi
if ! dpkg-query -W -f='${Status}' docker-ce 2>/dev/null | grep -q 'install ok installed'; then
    for package in docker.io docker-compose docker-compose-v2 podman-docker containerd runc; do
        if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q 'install ok installed'; then
            echo "Existing $package needs manual review; no packages were removed." >&2; exit 1
        fi
    done
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y ca-certificates curl
    install -d -m 755 /etc/apt/keyrings
    if [[ ! -e /etc/apt/keyrings/docker.asc ]]; then curl -fSL --retry 2 https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc; fi
    chmod a+r /etc/apt/keyrings/docker.asc
    source_file=/etc/apt/sources.list.d/docker.sources
    source_content=$'Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: noble\nComponents: stable\nArchitectures: amd64\nSigned-By: /etc/apt/keyrings/docker.asc'
    if [[ -e "$source_file" ]] && [[ "$(cat "$source_file")" != "$source_content" ]]; then
        echo 'An existing different docker.sources was preserved. Review it manually.' >&2; exit 1
    fi
    printf '%s\n' "$source_content" > "$source_file"
    apt-get update
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
docker compose version
for container in rustdesk-hbbs rustdesk-hbbr; do
    if docker inspect "$container" >/dev/null 2>&1; then
        owner="$(docker inspect "$container" --format '{{index .Config.Labels "com.docker.compose.project"}}')"
        [[ "$owner" == rustdesk-server && -e "$project/tutorial-owner.txt" ]] || { echo "Container $container already exists outside this tutorial project." >&2; exit 1; }
    fi
done
install -d -m 755 "$project"
printf '%s\n' 'RustDesk WSL2 tutorial package v1' > "$project/tutorial-owner.txt"
install -d -m 700 "$project/backups" "$project/data"
for file in compose.yaml .env; do if [[ -e "$project/$file" ]]; then cp -p "$project/$file" "$project/backups/${file}_$(date +%Y%m%d_%H%M%S)"; fi; done
cp "$bundle_dir/compose.yaml" "$project/compose.yaml"
printf 'RD_SERVER_HOST=%s\n' "$server_host" > "$project/.env"
chmod 600 "$project/.env"
python3 - "$bundle_dir" <<'PY'
import hashlib,json,sys
from pathlib import Path
root=Path(sys.argv[1]); manifest=json.loads((root/'payload/image-provenance.json').read_text())
with (root/'payload/rustdesk-server-1.1.16-linux-amd64.tar').open('rb') as stream:
    digest=hashlib.sha256()
    for block in iter(lambda:stream.read(1024*1024),b''):digest.update(block)
assert digest.hexdigest()==manifest['archive_sha256'],'Image archive digest mismatch'
PY
docker load -i "$bundle_dir/payload/rustdesk-server-1.1.16-linux-amd64.tar"
cd "$project"
docker compose config --quiet
docker compose up -d hbbs
for attempt in {1..30}; do [[ -s data/id_ed25519 && -s data/id_ed25519.pub ]] && break; sleep 1; done
test -s data/id_ed25519; test -s data/id_ed25519.pub
chmod 600 data/id_ed25519
docker compose up -d hbbr
before="$(docker inspect rustdesk-hbbs rustdesk-hbbr --format '{{.Name}} {{.State.StartedAt}} {{.RestartCount}}')"
sleep 15
after="$(docker inspect rustdesk-hbbs rustdesk-hbbr --format '{{.Name}} {{.State.StartedAt}} {{.RestartCount}}')"
[[ "$before" == "$after" ]] || { echo 'A container restarted during readiness checking; inspect docker compose logs.' >&2; exit 1; }
python3 - <<'PY'
import json,socket,subprocess
containers=json.loads(subprocess.check_output(['docker','inspect','rustdesk-hbbs','rustdesk-hbbr']))
assert all(c['State']['Running'] for c in containers),'Containers are not running; inspect logs'
for port in (21115,21116,21117):
    with socket.create_connection(('127.0.0.1',port),3):pass
print('Containers running and Linux TCP checks passed.')
PY
docker compose ps
echo 'Public key (each new server generates its own):'
cat data/id_ed25519.pub
printf '\n'
