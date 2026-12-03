#!/usr/bin/env bash
#
# Jellyfin für Samsung Tizen bauen und auf den TV installieren (Linux / macOS / WSL)
#
#   ./install.sh                 # nutzt config.env
#   ./install.sh 192.168.1.50    # TV-IP direkt angeben
#   ./install.sh --build-only    # nur output/Jellyfin.wgt bauen
#   ./install.sh --fresh         # Docker-Cache ignorieren, alles neu bauen
#
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

IMAGE=jellyfin-tizen-kit:local
FRESH=0
BUILD_ONLY=0
ARG_IP=""

for a in "$@"; do
  case "$a" in
    --fresh)      FRESH=1 ;;
    --build-only) BUILD_ONLY=1 ;;
    -h|--help)    sed -n '2,10p' "$0"; exit 0 ;;
    *)            ARG_IP="$a" ;;
  esac
done

# config.env laden (KEY=VALUE, CRLF-tolerant)
if [ -f config.env ]; then
  set -a
  # shellcheck disable=SC1091
  . <(sed 's/\r$//' config.env)
  set +a
fi

TV_IP="${ARG_IP:-${TV_IP:-}}"
[ "$BUILD_ONLY" = 1 ] && TV_IP=""

command -v docker >/dev/null || { echo "Docker ist nicht installiert: https://docs.docker.com/engine/install/" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker läuft nicht oder keine Rechte (sudo oder Benutzer in Gruppe 'docker')." >&2; exit 1; }

if [ -z "$TV_IP" ] && [ "$BUILD_ONLY" = 0 ]; then
  read -r -p "IP-Adresse des Samsung-TVs (leer = nur bauen): " TV_IP
fi

# --- IP dieses Rechners ermitteln, über die der TV erreicht wird ("Host PC IP") ---
HOST_IP=""
if [ -n "$TV_IP" ]; then
  if command -v ip >/dev/null; then
    HOST_IP="$(ip -4 route get "$TV_IP" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1)"
  elif command -v route >/dev/null && command -v ipconfig >/dev/null; then   # macOS
    iface="$(route -n get "$TV_IP" 2>/dev/null | awk '/interface:/{print $2}')"
    [ -n "$iface" ] && HOST_IP="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
  fi
  echo
  echo "  ┌──────────────────────────────────────────────────────────────────────┐"
  printf "  │ %-68s │\n" "IP des TVs (TV_IP):                     $TV_IP"
  printf "  │ %-68s │\n" "Am TV im Developer Mode als Host PC IP: ${HOST_IP:-<IP dieses Rechners>}"
  printf "  │ %-68s │\n" "(NICHT die IP des TVs eintragen! Danach TV kalt neu starten.)"
  echo "  └──────────────────────────────────────────────────────────────────────┘"
  echo
fi

# --- passende jellyfin-web Version zur Server-Version ermitteln ---
if [ -z "${JELLYFIN_WEB_REF:-}" ] && [ -n "${JELLYFIN_SERVER_URL:-}" ]; then
  echo "==> Ermittle Jellyfin-Server-Version von ${JELLYFIN_SERVER_URL%/}"
  ver="$(curl -fsSL --max-time 10 "${JELLYFIN_SERVER_URL%/}/System/Info/Public" 2>/dev/null \
        | grep -o '"Version":"[0-9][0-9.]*"' | grep -o '[0-9]\+\.[0-9]\+' | head -n1 || true)"
  if [ -n "$ver" ]; then
    JELLYFIN_WEB_REF="release-${ver}.z"
    echo "    Server $ver -> jellyfin-web Branch $JELLYFIN_WEB_REF"
  else
    echo "    Server nicht erreichbar – verwende master" >&2
  fi
fi
JELLYFIN_WEB_REF="${JELLYFIN_WEB_REF:-master}"
JELLYFIN_TIZEN_REF="${JELLYFIN_TIZEN_REF:-master}"

# täglich neu klonen, sonst Docker-Cache nutzen
CACHE_BUST="$(date +%Y%m%d)"
build_flags=(--pull --platform linux/amd64)
[ "$FRESH" = 1 ] && build_flags+=(--no-cache)

echo "==> Baue Image (jellyfin-web: $JELLYFIN_WEB_REF, jellyfin-tizen: $JELLYFIN_TIZEN_REF)"
docker build "${build_flags[@]}" \
  --build-arg JELLYFIN_WEB_REF="$JELLYFIN_WEB_REF" \
  --build-arg JELLYFIN_TIZEN_REF="$JELLYFIN_TIZEN_REF" \
  --build-arg CACHE_BUST="$CACHE_BUST" \
  ${NODE_VERSION:+--build-arg NODE_VERSION="$NODE_VERSION"} \
  -t "$IMAGE" .

mkdir -p certificates output

echo "==> Starte Signieren/Installation"
# Host-Netz (Linux): Container nutzt direkt die LAN-IP des Hosts -> genau die IP,
# die im Developer Mode des TVs als "Host PC IP" eingetragen ist. Kein NAT, keine
# Kollision des Docker-Bridge-Netzes mit dem Heimnetz.
DOCKER_NETWORK="${DOCKER_NETWORK:-host}"
net_args=()
[ "$DOCKER_NETWORK" != "bridge" ] && net_args=(--network "$DOCKER_NETWORK")
echo "    Docker-Netz: $DOCKER_NETWORK"

docker run --rm -it --platform linux/amd64 \
  "${net_args[@]}" \
  --ulimit nofile=1024:65536 \
  -v "$PWD/certificates:/certificates" \
  -v "$PWD/output:/output" \
  -e CERT_PASSWORD="${CERT_PASSWORD:-}" \
  -e DISTRIBUTOR_PASSWORD="${DISTRIBUTOR_PASSWORD:-}" \
  -e AUTO_REINSTALL="${AUTO_REINSTALL:-1}" \
  -e LAUNCH_AFTER_INSTALL="${LAUNCH_AFTER_INSTALL:-1}" \
  -e HOST_IP="$HOST_IP" \
  "$IMAGE" ${TV_IP:+"$TV_IP"}
