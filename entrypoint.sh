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

# Auffälliger Hinweis-Kasten (gelb)
notice_box() {   # ohne rechten Rand: Umlaute würden die Ausrichtung sonst verschieben
  local line bar="════════════════════════════════════════════════════════════════════════"
  printf '\n\033[1;33m  ╔%s\033[0m\n' "$bar"
  for line in "$@"; do
    printf '\033[1;33m  ║\033[0m %s\n' "$line"
  done
  printf '\033[1;33m  ╚%s\033[0m\n\n' "$bar"
}

# SHA-256-Fingerprint des Autor-Zertifikats (zum Wiedererkennen)
cert_fingerprint() {
  command -v openssl >/dev/null || return 0
  openssl pkcs12 -in "$CERT_DIR/author.p12" -passin "pass:$CERT_PASSWORD" -nokeys 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//' | cut -c1-23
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
  CERT_NEW=0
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
  CERT_NEW=1
  notice_box \
    "NEUES SIGNIER-ZERTIFIKAT ERZEUGT – BITTE SICHERN" \
    "" \
    "  certificates/author.p12     (Zertifikat)" \
    "  certificates/password.txt   (Passwort dazu, wird automatisch gelesen)" \
    "" \
    "Der TV merkt sich dieses Zertifikat. Updates müssen damit signiert sein." \
    "Geht der Ordner verloren, wird beim nächsten Update die App gelöscht und" \
    "neu installiert (Server-Login und App-Einstellungen gehen verloren)." \
    "Notfalls Jellyfin am TV manuell löschen (Apps -> Jellyfin -> Löschen)" \
    "und das Script erneut ausführen." \
    "" \
    "=> Ordner 'certificates' zusammen sichern (Backup, Passwortmanager o. ä.)." \
    "   Nicht ins Git-Repo committen (steht in .gitignore)."
fi

ensure_legacy_p12 "$CERT_DIR/author.p12" "$CERT_PASSWORD"
CERT_FP="$(cert_fingerprint || true)"
[ -n "$CERT_FP" ] && echo "  Zertifikat-Fingerprint (SHA-256, gekürzt): $CERT_FP"
[ -f "$CERT_DIR/distributor.p12" ] && ensure_legacy_p12 "$CERT_DIR/distributor.p12" "${DISTRIBUTOR_PASSWORD:-$CERT_PASSWORD}"

# Security-Profil
# Die Tizen-CLI erwartet die Passwörter in profiles.xml in ihrem eigenen verschlüsselten
# Format; Klartext führt zu einer interaktiven Abfrage, "security-profiles add" im
# Container zu "Invaild password". Das Basis-Image bringt ein funktionierendes Profil
# ("dev", Beispiel-Zertifikat mit Passwort "developer") inkl. verschlüsseltem Passwort mit.
# Wir verwenden dieses verschlüsselte Passwort und verpacken unsere Zertifikate dafür
# temporär mit dem Passwort "developer" neu (die Dateien in certificates/ bleiben unverändert).
SAMPLE_PW="developer"
IMAGE_PROFILES="$HOME/tizen-studio-data/profile/profiles.xml"
[ -f "$IMAGE_PROFILES" ] || die "Profil-Datei des Basis-Images fehlt: $IMAGE_PROFILES"
command -v openssl >/dev/null || die "openssl fehlt im Image."

# Original-Profil sichern (falls ein früherer Lauf im selben Container es verändert hat)
[ -f "$IMAGE_PROFILES.orig" ] || cp "$IMAGE_PROFILES" "$IMAGE_PROFILES.orig"
IMAGE_PROFILES="$IMAGE_PROFILES.orig"

PROFILE="$(sed -n 's/.*<profiles[^>]*active="\([^"]*\)".*/\1/p' "$IMAGE_PROFILES" | head -n1)"
ENC_PW="$(grep 'distributor="0"' "$IMAGE_PROFILES" | sed -n 's/.*password="\([^"]*\)".*/\1/p' | head -n1)"
SAMPLE_KEY="$(grep 'distributor="0"' "$IMAGE_PROFILES" | sed -n 's/.*key="\([^"]*\)".*/\1/p' | head -n1)"
[ -n "$PROFILE" ] && [ -n "$ENC_PW" ] || die "Profil des Basis-Images konnte nicht gelesen werden."
if [ -f "$SAMPLE_KEY" ] && ! openssl pkcs12 -in "$SAMPLE_KEY" -passin "pass:$SAMPLE_PW" -noout 2>/dev/null \
   && ! openssl pkcs12 -legacy -in "$SAMPLE_KEY" -passin "pass:$SAMPLE_PW" -noout 2>/dev/null; then
  die "Beispiel-Zertifikat des Basis-Images hat nicht das Passwort '$SAMPLE_PW' – Basis-Image hat sich geändert."
fi

# .p12 mit neuem Passwort im Legacy-Format (3DES/SHA1) neu verpacken
repack_p12() {  # <quelle> <passwort> <ziel>
  local src="$1" pw="$2" dst="$3" name tmp
  tmp="$(mktemp -d)"
  openssl pkcs12 -in "$src" -passin "pass:$pw" -nodes -out "$tmp/all.pem" 2>/dev/null \
    || openssl pkcs12 -legacy -in "$src" -passin "pass:$pw" -nodes -out "$tmp/all.pem" 2>/dev/null \
    || die "Passwort passt nicht zu $(basename "$src") bzw. Datei unlesbar."
  name="$(sed -n 's/^ *friendlyName: *//p' "$tmp/all.pem" | head -n1)"
  openssl pkcs12 -export -in "$tmp/all.pem" -passout "pass:$SAMPLE_PW" \
      -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
      ${name:+-name "$name"} -out "$dst" 2>/dev/null \
    || die "Neu-Verpacken von $(basename "$src") fehlgeschlagen."
  rm -rf "$tmp"
}

SIGN_DIR="$HOME/jellyfin-kit-sign"
mkdir -p "$SIGN_DIR"
repack_p12 "$CERT_DIR/author.p12" "$CERT_PASSWORD" "$SIGN_DIR/author.p12"
echo "  Autor-Zertifikat für die Signatur vorbereitet."

PROFILES_XML="$HOME/tizen-studio-data/profile/jellyfin-kit-profiles.xml"
mkdir -p "$(dirname "$PROFILES_XML")"
# Autor-Zeile: nur den Schlüsselpfad ersetzen (verschlüsseltes Passwort "developer" bleibt)
sed "/distributor=\"0\"/ s#key=\"[^\"]*\"#key=\"$SIGN_DIR/author.p12\"#" "$IMAGE_PROFILES" > "$PROFILES_XML"

if [ -f "$CERT_DIR/distributor.p12" ]; then
  echo "Verwende eigenes Distributor-Zertifikat: certificates/distributor.p12"
  repack_p12 "$CERT_DIR/distributor.p12" "${DISTRIBUTOR_PASSWORD:-$CERT_PASSWORD}" "$SIGN_DIR/distributor.p12"
  sed -i "/distributor=\"1\"/ s#key=\"[^\"]*\"#key=\"$SIGN_DIR/distributor.p12\"#; \
          /distributor=\"1\"/ s#password=\"[^\"]*\"#password=\"$ENC_PW\"#; \
          /distributor=\"1\"/ s#ca=\"[^\"]*\"#ca=\"\"#" "$PROFILES_XML"
else
  echo "Verwende Standard-Tizen-Distributor-Zertifikat."
fi

# Prüfen, ob alle im Profil referenzierten Dateien existieren
while read -r f; do
  [ -e "$f" ] || warn "Im Profil referenzierte Datei fehlt: $f"
done < <(grep -oE '(key|ca)="[^"]+"' "$PROFILES_XML" | sed -E 's/^(key|ca)="//; s/"$//' | sort -u)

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
  [ "${CERT_NEW:-0}" = 1 ] && notice_box \
    "ERINNERUNG: Ordner 'certificates' sichern!" \
    "Ohne author.p12 + password.txt sind Updates nur per Neuinstallation möglich."
  exit 0
fi

###########################################################################
# 3. Mit dem TV verbinden
###########################################################################
log "Verbinde mit TV $TV_IP"

# 1) Ist der sdb-Port des TVs aus dem Container erreichbar?
if timeout 4 bash -c "exec 3<>/dev/tcp/$TV_IP/$SDB_PORT" 2>/dev/null; then
  echo "  Port $SDB_PORT am TV ist erreichbar."
  port_open=1
else
  port_open=0
  warn "Port $SDB_PORT am TV ist NICHT erreichbar."
fi

# IP des Docker-Hosts, die am TV als "Host PC IP" eingetragen sein muss
if [ -z "${HOST_IP:-}" ] && command -v ip >/dev/null; then
  cand="$(ip -4 route get "$TV_IP" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1)"
  case "$cand" in 172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;; *) HOST_IP="$cand" ;; esac  # keine Docker-Bridge-IP
fi
HOST_IP_TXT="${HOST_IP:-die LAN-IP des Rechners, auf dem Docker läuft}"
echo "  TV-IP:                                   $TV_IP"
echo "  Am TV als 'Host PC IP' eingetragen sein: $HOST_IP_TXT  (NICHT $TV_IP)"

sdb kill-server >/dev/null 2>&1 || true
sdb start-server 2>&1 | sed 's/^/  /' || true
connected=0
for i in 1 2 3 4 5; do
  out="$(sdb connect "$TV_IP:$SDB_PORT" 2>&1 || true)"
  echo "  sdb connect: $out"
  if sdb devices | grep -E "^${TV_IP}(:${SDB_PORT})?[[:space:]]+device" >/dev/null; then
    connected=1; break
  fi
  echo "  Versuch $i fehlgeschlagen, neuer Versuch in 3 s ..."
  sleep 3
done
sdb devices
if [ "$connected" != 1 ]; then
  if [ "$port_open" = 0 ]; then
    die "Port $SDB_PORT am TV ($TV_IP) ist nicht erreichbar. Ursachen:
  - Developer Mode aus oder 'Host PC IP' falsch (richtig: $HOST_IP_TXT, NICHT $TV_IP),
  - Developer Mode nach dem Aktivieren nicht per Kaltstart übernommen
    (Netzstecker 30 s ziehen oder Power-Taste halten, bis das Samsung-Logo erscheint),
  - Firewall/VLAN-Trennung zwischen Docker-Host und TV,
  - Docker-Netz kollidiert mit dem Heimnetz (z. B. Bridge 192.168.x.x) – dann DOCKER_NETWORK=host verwenden."
  else
    die "Port $SDB_PORT ist offen, aber der TV lehnt die Verbindung ab.
  Fast immer ist am TV die falsche 'Host PC IP' eingetragen – häufig die IP des TVs selbst.
  So korrigieren:
    1. Am TV: Apps -> 1 2 3 4 5 -> Developer Mode
    2. Host PC IP = $HOST_IP_TXT
       (NICHT die TV-IP $TV_IP, nicht eine Container-, VPN- oder WSL-IP)
    3. TV kalt neu starten (Netzstecker ca. 30 s ziehen) und Script erneut ausführen."
  fi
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

CERT_CONFLICT=0
if ! grep -qi "successfully installed" <<<"$out"; then
  grep -qiE "certificate (not match|mismatch)|-11\]" <<<"$out" && CERT_CONFLICT=1
  if [ "$CERT_CONFLICT" = 1 ] && [ "$AUTO_REINSTALL" = 1 ] && [ -n "$APP_ID" ]; then
    warn "Vorhandene Jellyfin-App ist mit einem anderen Zertifikat signiert"
    warn "(z. B. weil der Ordner 'certificates' verloren ging oder die App anders installiert wurde)."
    warn "Deinstalliere $APP_ID und installiere neu (Server-Login muss danach neu eingegeben werden)."
    tizen uninstall -p "$APP_ID" -t "$TV_NAME" || true
    out="$(install_app)"; echo "$out"
  fi
fi

if ! grep -qi "successfully installed" <<<"$out"; then
  if [ "$CERT_CONFLICT" = 1 ]; then
    notice_box \
      "Jellyfin ist auf dem TV bereits mit einem ANDEREN Zertifikat installiert." \
      "Ein Update ist damit nicht möglich$([ "$AUTO_REINSTALL" = 1 ] && echo ', automatisches Entfernen schlug fehl')." \
      "" \
      "Lösung – App am TV einfach löschen und neu installieren:" \
      "  1. Am TV: Home -> Apps -> (Zahnrad) Einstellungen" \
      "     bzw. auf der Jellyfin-Kachel Navigationstaste unten / gedrückt halten" \
      "  2. Jellyfin auswählen -> Löschen" \
      "  3. Dieses Script erneut ausführen" \
      "" \
      "Danach Server-Adresse und Login in der App neu eingeben."
  fi
  die "Installation fehlgeschlagen – siehe Ausgabe oben (Tipps im README unter 'Fehlerbehebung')."
fi

if [ "$LAUNCH_AFTER_INSTALL" = 1 ] && [ -n "$APP_ID" ]; then
  log "Starte Jellyfin auf dem TV"
  tizen run -p "$APP_ID" -t "$TV_NAME" >/dev/null 2>&1 || warn "Start fehlgeschlagen – App manuell über Apps öffnen."
fi

sdb disconnect "$TV_IP" >/dev/null 2>&1 || true
log "Fertig – Jellyfin ist auf dem TV installiert."
[ "${CERT_NEW:-0}" = 1 ] && notice_box \
  "ERINNERUNG: Ordner 'certificates' sichern!" \
  "Ohne author.p12 + password.txt sind Updates nur per Neuinstallation möglich."
