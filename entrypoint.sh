#!/usr/bin/env bash
#
# Läuft IM Container: signiert + packt Jellyfin.wgt und installiert es auf den TV.
#
# Aufruf:  <image> [TV_IP]
#   ohne TV_IP wird nur Jellyfin.wgt nach /output gebaut.
#
# Umgebungsvariablen:
#   TV_IP                 IP des Samsung-TVs (alternativ 1. Argument)
#   CERT_PASSWORD         Passwort für author.p12 (bei eigenem/Samsung-Zertifikat)
#   DISTRIBUTOR_PASSWORD  Passwort für distributor.p12 (Default: CERT_PASSWORD)
#   AUTO_REINSTALL        1 = bei "certificate not match" alte App entfernen und neu installieren (Default 1)
#   LAUNCH_AFTER_INSTALL  1 = App nach der Installation starten (Default 1)
#
# Volumes:
#   /certificates  author.p12 [distributor.p12] [device-profile.xml] [password.txt]
#                  Fehlt author.p12, wird eines erzeugt und HIER gespeichert, damit
#                  spätere Updates mit demselben Zertifikat signiert werden.
#   /output        hierhin wird Jellyfin.wgt kopiert

set -euo pipefail

TV_IP="${1:-${TV_IP:-}}"
CERT_DIR=/certificates
OUT_DIR=/output
SRC_DIR=/opt/jellyfin-tizen
WORK_DIR=/tmp/jellyfin-tizen
PROFILE=jellyfin-kit
AUTO_REINSTALL="${AUTO_REINSTALL:-1}"
LAUNCH_AFTER_INSTALL="${LAUNCH_AFTER_INSTALL:-1}"
SDB_PORT=26101

log()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\n\033[1;31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }

# letzte Zeilen des tizen-CLI-Logs ausgeben (Fehlerdetails stehen nur dort)
show_cli_log() {
  local f
  f="$(find /tizen-studio /home /root /tmp "$PWD" -type f -name 'cli.log' 2>/dev/null \
        | xargs -r ls -t 2>/dev/null | head -n1 || true)"
  if [ -n "$f" ]; then
    printf '\n----- %s (letzte 60 Zeilen) -----\n' "$f" >&2
    tail -n 60 "$f" >&2
    printf -- '----- Ende cli.log -----\n' >&2
  else
    warn "cli.log nicht gefunden."
  fi
}

# Die Signierbibliothek der Tizen-CLI kann .p12-Dateien im modernen Format
# (PBES2/AES-256, MAC SHA-256 – Default ab Java 11.0.12/17 und OpenSSL 3) nicht lesen
# und meldet dann "Invaild password". Solche Dateien ins alte Format (3DES/SHA1) umwandeln.
ensure_legacy_p12() {
  local file="$1" pw="$2" info name tmp
  command -v openssl >/dev/null || { warn "openssl fehlt – kann Format von $(basename "$file") nicht prüfen."; return 0; }
  info="$(openssl pkcs12 -in "$file" -passin "pass:$pw" -info -noout 2>&1 || true)"
  if grep -qiE 'mac verify failure|invalid password' <<<"$info"; then
    die "Passwort passt nicht zu $(basename "$file") (CERT_PASSWORD/DISTRIBUTOR_PASSWORD bzw. password.txt prüfen)."
  fi
  grep -qE 'PBES2|MAC: ?sha(256|384|512)' <<<"$info" || { echo "  $(basename "$file"): Format OK (legacy)"; return 0; }

  echo "  $(basename "$file"): modernes PKCS12-Format erkannt – wandle in Legacy-Format um"
  name="$(openssl pkcs12 -in "$file" -passin "pass:$pw" -nokeys 2>/dev/null \
          | sed -n 's/^ *friendlyName: *//p' | head -n1)"
  tmp="$(mktemp -d)"
  openssl pkcs12 -in "$file" -passin "pass:$pw" -nodes -out "$tmp/all.pem" 2>/dev/null \
    || die "Konnte $(basename "$file") nicht lesen."
  openssl pkcs12 -export -in "$tmp/all.pem" -passout "pass:$pw" \
      -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
      ${name:+-name "$name"} -out "$tmp/legacy.p12" 2>/dev/null \
    || die "Umwandeln von $(basename "$file") ins Legacy-Format fehlgeschlagen."
  [ -f "$file.orig" ] || cp "$file" "$file.orig"
  cp "$tmp/legacy.p12" "$file"
  rm -rf "$tmp"
  echo "  $(basename "$file") umgewandelt (Original: $(basename "$file").orig)"
}

command -v tizen >/dev/null || die "tizen-CLI nicht im PATH gefunden."
TIZEN_BIN="$(readlink -f "$(command -v tizen)")"
TIZEN_STUDIO="${TIZEN_BIN%/tools/ide/bin/tizen}"
echo "Tizen-CLI: $TIZEN_BIN  (Tizen Studio: $TIZEN_STUDIO, User: $(id -un), HOME: $HOME)"

# Die CLI erwartet Tizen Studio teils unter $HOME/tizen-studio (z. B. für das
# Standard-Distributor-Zertifikat). Liegt es woanders, per Symlink verfügbar machen.
if [ ! -e "$HOME/tizen-studio" ] && [ -d "$TIZEN_STUDIO" ]; then
  ln -s "$TIZEN_STUDIO" "$HOME/tizen-studio" 2>/dev/null \
    && echo "Symlink angelegt: $HOME/tizen-studio -> $TIZEN_STUDIO" \
    || warn "Konnte $HOME/tizen-studio nicht anlegen."
fi
command -v sdb   >/dev/null || die "sdb nicht im PATH gefunden."

[ -f "$SRC_DIR/.buildinfo" ] && { log "Build-Info"; cat "$SRC_DIR/.buildinfo"; }

mkdir -p "$CERT_DIR" "$OUT_DIR"

###########################################################################
# 1. Zertifikat / Security-Profil
###########################################################################
log "Zertifikat vorbereiten"

if ! grep -q " $CERT_DIR " /proc/mounts 2>/dev/null; then
  warn "$CERT_DIR ist kein eingebundenes Volume – das Zertifikat geht nach diesem Lauf verloren!"
  warn "Container mit  -v \"<Pfad>/certificates:$CERT_DIR\"  starten (install.sh/install.ps1 tun das)."
fi

if [ -z "${CERT_PASSWORD:-}" ] && [ -f "$CERT_DIR/password.txt" ]; then
  CERT_PASSWORD="$(tr -d '\r\n' < "$CERT_DIR/password.txt")"
fi

if [ -f "$CERT_DIR/author.p12" ]; then
  [ -n "${CERT_PASSWORD:-}" ] || die "author.p12 gefunden, aber kein Passwort (CERT_PASSWORD oder certificates/password.txt)."
  echo "Verwende vorhandenes Autor-Zertifikat: certificates/author.p12"
else
  echo "Kein author.p12 vorhanden – erzeuge ein neues Tizen-Autor-Zertifikat."
  CERT_PASSWORD="${CERT_PASSWORD:-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')}"
  # keystore.pkcs12.legacy: Java soll das alte PKCS12-Format (3DES/SHA1) schreiben,
  # das die Signierbibliothek der Tizen-CLI lesen kann.
  JAVA_TOOL_OPTIONS="-Dkeystore.pkcs12.legacy ${JAVA_TOOL_OPTIONS:-}" \
    tizen certificate -a jellyfin -p "$CERT_PASSWORD" -c DE -n "Jellyfin Tizen" -f jellyfin-kit-author >/dev/null 2>&1 || true
  generated="$(find / -xdev -type f -name 'jellyfin-kit-author.p12' 2>/dev/null | head -n1 || true)"
  [ -n "$generated" ] || die "Zertifikat wurde nicht erzeugt (tizen certificate)."
  cp "$generated" "$CERT_DIR/author.p12"
  printf '%s\n' "$CERT_PASSWORD" > "$CERT_DIR/password.txt"
  chmod 600 "$CERT_DIR/author.p12" "$CERT_DIR/password.txt" 2>/dev/null || true
  echo "Gespeichert: certificates/author.p12 + certificates/password.txt (gut aufheben – für Updates nötig!)"
fi

ensure_legacy_p12 "$CERT_DIR/author.p12" "$CERT_PASSWORD"
[ -f "$CERT_DIR/distributor.p12" ] && ensure_legacy_p12 "$CERT_DIR/distributor.p12" "${DISTRIBUTOR_PASSWORD:-$CERT_PASSWORD}"

# Security-Profil direkt schreiben. "tizen security-profiles add" speichert die
# Passwörter verschlüsselt, die die CLI beim Signieren im Container nicht wieder
# entschlüsseln kann ("Invaild password"). Klartext-Passwörter in profiles.xml
# werden von der CLI akzeptiert.
xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<<"$1"; }

DEFAULT_DIST_DIR="$TIZEN_STUDIO/tools/certificate-generator/certificates/distributor"
if [ -f "$CERT_DIR/distributor.p12" ]; then
  echo "Verwende eigenes Distributor-Zertifikat: certificates/distributor.p12"
  DIST_KEY="$CERT_DIR/distributor.p12"
  DIST_PW="${DISTRIBUTOR_PASSWORD:-$CERT_PASSWORD}"
  DIST_CA=""
else
  echo "Verwende Standard-Tizen-Distributor-Zertifikat."
  DIST_KEY="$DEFAULT_DIST_DIR/tizen-distributor-signer.p12"
  DIST_PW="tizenpkcs12passfordsigner"
  DIST_CA="$DEFAULT_DIST_DIR/tizen-distributor-ca.cer"
  [ -f "$DIST_KEY" ] || DIST_KEY="$(find "$TIZEN_STUDIO" -name tizen-distributor-signer.p12 2>/dev/null | head -n1)"
  [ -f "$DIST_CA" ]  || DIST_CA="$(find "$TIZEN_STUDIO" -name tizen-distributor-ca.cer 2>/dev/null | head -n1)"
fi
[ -f "$DIST_KEY" ] || die "Distributor-Zertifikat nicht gefunden."
echo "  Distributor: $DIST_KEY"

# Passwörter vorab mit OpenSSL prüfen
if command -v openssl >/dev/null; then
  openssl pkcs12 -in "$CERT_DIR/author.p12" -passin "pass:$CERT_PASSWORD" -noout 2>/dev/null \
    || die "Passwort passt nicht zu author.p12."
  openssl pkcs12 -in "$DIST_KEY" -passin "pass:$DIST_PW" -noout 2>/dev/null \
    || openssl pkcs12 -legacy -in "$DIST_KEY" -passin "pass:$DIST_PW" -noout 2>/dev/null \
    || die "Passwort passt nicht zum Distributor-Zertifikat ($DIST_KEY)."
  echo "  Passwörter geprüft: OK"
fi

PROFILES_XML="$HOME/tizen-studio-data/profile/jellyfin-kit-profiles.xml"
mkdir -p "$(dirname "$PROFILES_XML")"
cat > "$PROFILES_XML" <<XML
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<profiles active="$PROFILE" version="3.1">
<profile name="$PROFILE">
<profileitem ca="" distributor="0" key="$(xml_escape "$CERT_DIR/author.p12")" password="$(xml_escape "$CERT_PASSWORD")" rootca=""/>
<profileitem ca="$(xml_escape "$DIST_CA")" distributor="1" key="$(xml_escape "$DIST_KEY")" password="$(xml_escape "$DIST_PW")" rootca=""/>
<profileitem ca="" distributor="2" key="" password="" rootca=""/>
</profile>
</profiles>
XML
chmod 600 "$PROFILES_XML" 2>/dev/null || true

# Die CLI signiert nur mit Profilen aus der in cli-config hinterlegten Datei.
tizen cli-config "profiles.path=$PROFILES_XML" >/dev/null 2>&1 \
  || warn "tizen cli-config profiles.path konnte nicht gesetzt werden."
echo "  profiles.path = $PROFILES_XML"

if ! tizen security-profiles list 2>/dev/null | grep -qw "$PROFILE"; then
  tizen security-profiles list 2>&1 | sed 's/^/  /' || true
  show_cli_log
  die "Security-Profil '$PROFILE' wird von der Tizen-CLI nicht erkannt (Log oben)."
fi
echo "Security-Profil '$PROFILE' aktiv."

###########################################################################
# 2. Packen + signieren
###########################################################################
log "Jellyfin.wgt bauen und signieren"

rm -rf "$WORK_DIR"
cp -a "$SRC_DIR" "$WORK_DIR"
cd "$WORK_DIR"

tizen build-web \
  -e ".*" -e "gulpfile.babel.js" -e "README.md" -e "node_modules/*" \
  -e "package*.json" -e "yarn.lock" \
  -- "$WORK_DIR"

tizen package -t wgt -s "$PROFILE" -o "$WORK_DIR" -- "$WORK_DIR/.buildResult" 2>&1 | sed 's/^/  /' || true

WGT="$(find "$WORK_DIR" -maxdepth 1 -name '*.wgt' | head -n1)"
if [ -z "$WGT" ]; then
  show_cli_log
  die "Kein .wgt erzeugt – siehe Ausgabe von 'tizen package' und cli.log oben."
fi
WGT_NAME="$(basename "$WGT")"
cp "$WGT" "$OUT_DIR/$WGT_NAME"
echo "Paket: output/$WGT_NAME ($(du -h "$WGT" | cut -f1))"

APP_ID="$(sed -n 's/.*<tizen:application[^>]*id="\([^"]*\)".*/\1/p' "$WORK_DIR/config.xml" | head -n1)"
[ -n "$APP_ID" ] && echo "App-ID: $APP_ID"

if [ -z "$TV_IP" ]; then
  log "Keine TV-IP angegeben – nur gebaut, nicht installiert."
  exit 0
fi

###########################################################################
# 3. Mit dem TV verbinden
###########################################################################
log "Verbinde mit TV $TV_IP"

sdb start-server >/dev/null 2>&1 || true
connected=0
for i in 1 2 3 4 5; do
  sdb connect "$TV_IP" >/dev/null 2>&1 || true
  if sdb devices | grep -E "^${TV_IP}(:${SDB_PORT})?[[:space:]]+device" >/dev/null; then
    connected=1; break
  fi
  echo "  Versuch $i fehlgeschlagen, neuer Versuch in 3 s ..."
  sleep 3
done
sdb devices
if [ "$connected" != 1 ]; then
  die "Keine Verbindung zum TV. Prüfen:
  - TV an und im selben Netz?
  - Developer Mode aktiv (Apps -> 12345 eingeben)?
  - Als 'Host PC IP' die IP DES RECHNERS eingetragen, auf dem Docker läuft?
  - TV nach Aktivieren des Developer Mode komplett neu gestartet (Netzstecker/lang Power drücken)?"
fi

TV_NAME="$(sdb devices | awk -v ip="$TV_IP" '$1 ~ "^"ip {$1=""; $2=""; sub(/^[ \t]+/, ""); print; exit}')"
[ -n "$TV_NAME" ] || die "Gerätename des TVs konnte nicht ermittelt werden."
echo "TV-Gerätename: $TV_NAME"

if [ -f "$CERT_DIR/device-profile.xml" ]; then
  log "device-profile.xml (Samsung-Zertifikat) auf den TV übertragen"
  sdb -s "${TV_IP}:${SDB_PORT}" push "$CERT_DIR/device-profile.xml" /home/developer/ \
    || warn "Übertragen von device-profile.xml fehlgeschlagen – versuche trotzdem zu installieren."
fi

###########################################################################
# 4. Installieren
###########################################################################
install_app() {
  (cd "$(dirname "$WGT")" && tizen install -n "$WGT_NAME" -t "$TV_NAME" 2>&1) || true
}

log "Installiere $WGT_NAME auf '$TV_NAME'"
out="$(install_app)"; echo "$out"

if ! grep -qi "successfully installed" <<<"$out"; then
  if grep -qiE "certificate (not match|mismatch)|-11\]" <<<"$out" && [ "$AUTO_REINSTALL" = 1 ] && [ -n "$APP_ID" ]; then
    warn "Vorhandene Jellyfin-App ist mit einem anderen Zertifikat signiert."
    warn "Deinstalliere $APP_ID und installiere neu (Server-Login muss danach neu eingegeben werden)."
    tizen uninstall -p "$APP_ID" -t "$TV_NAME" || true
    out="$(install_app)"; echo "$out"
  fi
fi

grep -qi "successfully installed" <<<"$out" || die "Installation fehlgeschlagen – siehe Ausgabe oben (Tipps im README unter 'Fehlerbehebung')."

if [ "$LAUNCH_AFTER_INSTALL" = 1 ] && [ -n "$APP_ID" ]; then
  log "Starte Jellyfin auf dem TV"
  tizen run -p "$APP_ID" -t "$TV_NAME" >/dev/null 2>&1 || warn "Start fehlgeschlagen – App manuell über Apps öffnen."
fi

sdb disconnect "$TV_IP" >/dev/null 2>&1 || true
log "Fertig – Jellyfin ist auf dem TV installiert."
