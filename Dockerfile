# syntax=docker/dockerfile:1
#
# Jellyfin für Samsung Tizen – Build aus den Quellen + Installation auf den TV
#
# Stufe 1 (web):    baut jellyfin-web und daraus das www/ von jellyfin-tizen
# Stufe 2 (final):  Tizen-CLI + sdb; signiert, packt und installiert zur Laufzeit
#
# Build-Argumente:
#   JELLYFIN_WEB_REF    Branch/Tag von jellyfin-web, passend zur Server-Version,
#                       z. B. release-10.10.z  (Default: master)
#   JELLYFIN_TIZEN_REF  Branch/Tag von jellyfin-tizen (Default: master)
#   NODE_VERSION        Node-Major-Version für den Web-Build (master braucht >= 24)
#   CACHE_BUST          beliebiger Wert; ändern erzwingt frisches Klonen

ARG NODE_VERSION=24

############################
# Stufe 1: Web-Build
############################
FROM node:${NODE_VERSION}-bookworm AS web

ARG JELLYFIN_WEB_REF=master
ARG JELLYFIN_TIZEN_REF=master
ARG CACHE_BUST=0

# jellyfin-web braucht beim Produktions-Build viel RAM
ENV NODE_OPTIONS=--max-old-space-size=6144 \
    npm_config_update_notifier=false \
    npm_config_fund=false \
    npm_config_audit=false

WORKDIR /src

# --- jellyfin-web klonen (Fallback auf master, falls Branch nicht existiert) ---
RUN echo "cache-bust: ${CACHE_BUST}" \
 && if git clone --depth 1 --branch "${JELLYFIN_WEB_REF}" https://github.com/jellyfin/jellyfin-web.git; then \
        echo ">> jellyfin-web: ${JELLYFIN_WEB_REF}"; \
    else \
        echo "!! Branch '${JELLYFIN_WEB_REF}' nicht gefunden – verwende master"; \
        git clone --depth 1 https://github.com/jellyfin/jellyfin-web.git; \
    fi

# --- jellyfin-web bauen -> dist/ ---
WORKDIR /src/jellyfin-web
RUN npm ci --no-audit \
 && USE_SYSTEM_FONTS=1 npm run build:production \
 && test -f dist/index.html

# --- jellyfin-tizen klonen und www/ erzeugen ---
WORKDIR /src
RUN git clone --depth 1 --branch "${JELLYFIN_TIZEN_REF}" https://github.com/jellyfin/jellyfin-tizen.git

WORKDIR /src/jellyfin-tizen
RUN JELLYFIN_WEB_DIR=/src/jellyfin-web/dist npm ci --no-audit \
 && test -f www/index.html \
 && { \
      echo "built:          $(date -u +%Y-%m-%dT%H:%M:%SZ)"; \
      echo "jellyfin-web:   ${JELLYFIN_WEB_REF} @ $(git -C /src/jellyfin-web rev-parse --short HEAD) (version $(node -p "require('/src/jellyfin-web/package.json').version"))"; \
      echo "jellyfin-tizen: ${JELLYFIN_TIZEN_REF} @ $(git rev-parse --short HEAD)"; \
    } > .buildinfo \
 && cat .buildinfo \
 && rm -rf node_modules .git

############################
# Stufe 2: Tizen-CLI
############################
FROM vitalets/tizen-webos-sdk AS final

# openssl: Umwandlung von .p12-Zertifikaten ins von der Tizen-CLI lesbare Legacy-Format
USER root
RUN (command -v openssl >/dev/null) \
 || (apt-get update && apt-get install -y --no-install-recommends openssl && rm -rf /var/lib/apt/lists/*)

COPY --from=web /src/jellyfin-tizen /opt/jellyfin-tizen
COPY entrypoint.sh /usr/local/bin/jellyfin-tizen-install

# CRLF entfernen (falls die Datei unter Windows bearbeitet wurde) + ausführbar machen
RUN sed -i 's/\r$//' /usr/local/bin/jellyfin-tizen-install \
 && chmod 755 /usr/local/bin/jellyfin-tizen-install \
 && chmod -R a+rwX /opt/jellyfin-tizen

VOLUME ["/certificates", "/output"]
ENTRYPOINT ["/usr/local/bin/jellyfin-tizen-install"]
