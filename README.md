# Jellyfin für Samsung-TV (Tizen) – aus den Quellen bauen und installieren

Ein Befehl baut [jellyfin-web](https://github.com/jellyfin/jellyfin-web) + [jellyfin-tizen](https://github.com/jellyfin/jellyfin-tizen)
aus dem aktuellen Quellcode, signiert das Paket und installiert es per WLAN/LAN auf den TV.
Alles läuft in Docker – **kein Tizen Studio, kein Node.js, kein Git auf dem Rechner nötig.**

```
install.sh / install.cmd
   └─ docker build
        ├─ Stufe 1 (node:24): jellyfin-web klonen → npm ci → build:production
        │                     jellyfin-tizen klonen → www/ erzeugen
        └─ Stufe 2 (Tizen-CLI-Image)
   └─ docker run
        ├─ Zertifikat erzeugen bzw. vorhandenes nutzen
        ├─ tizen build-web + tizen package  → output/Jellyfin.wgt
        ├─ sdb connect <TV-IP>
        ├─ tizen install (bei Zertifikatskonflikt: deinstallieren + neu)
        └─ tizen run (App starten)
```

## Einmalig: TV vorbereiten

Für den Developer Mode braucht man **zwei verschiedene IP-Adressen** – bitte nicht verwechseln:

| | Wo wird sie eingetragen? | Woher? |
|---|---|---|
| **IP des TVs** | in `config.env` als `TV_IP` (bzw. beim Start abgefragt) | TV: Einstellungen → Allgemein → Netzwerk → Netzwerkstatus → IP-Einstellungen |
| **IP des Rechners mit Docker** | **am TV** im Developer Mode als **„Host PC IP“** | zeigt `install.sh`/`install.cmd` beim Start an („Am TV als Host PC IP eintragen: …“) – oder `ip -4 addr` (Linux) / `ipconfig` (Windows) |

> ⚠️ **Bei „Host PC IP“ gehört NICHT die IP des TVs hinein**, sondern die des Rechners bzw.
> Servers, auf dem `install.sh`/`install.cmd` und Docker laufen. Der TV akzeptiert
> Installationen nur von genau dieser IP.

1. Rechner und TV im selben Netz.
2. Am TV **Apps** öffnen, dann auf der Fernbedienung `1 2 3 4 5` eingeben
   (bei manchen Modellen im Apps-Menü über *Einstellungen*).
3. **Developer Mode: On**, bei **Host PC IP** die **IP des Rechners mit Docker** eintragen
   (Beispiel: Rechner `192.168.1.20`, TV `192.168.1.50` → am TV `192.168.1.20` eintragen) → OK.
4. TV **kalt neu starten**: Netzstecker ca. 30 s ziehen oder Power-Taste halten, bis das
   Samsung-Logo erscheint. Normales Ausschalten mit der Fernbedienung reicht nicht.
5. Die **IP des TVs** in `config.env` als `TV_IP` eintragen.

## Einmalig: Docker

- **Linux:** Docker Engine installieren, Benutzer in die Gruppe `docker`.
- **Windows:** Docker Desktop (WSL2-Backend) installieren und starten.

## Benutzung

```bash
cp config.env.example config.env    # TV_IP und JELLYFIN_SERVER_URL eintragen
```

| | Linux / macOS | Windows |
|---|---|---|
| Bauen + installieren | `./install.sh` | `install.cmd` (Doppelklick) |
| TV-IP direkt angeben | `./install.sh 192.168.1.50` | `install.cmd 192.168.1.50` |
| Nur `.wgt` bauen | `./install.sh --build-only` | `install.cmd --build-only` |
| Alles neu bauen | `./install.sh --fresh` | `install.cmd --fresh` |

Der erste Lauf dauert ca. 5–15 Minuten (Web-Build). Am Ende steht
`Tizen application is successfully installed.` und Jellyfin startet auf dem TV.
Das fertige Paket liegt zusätzlich unter `output/Jellyfin.wgt`.

**Update später:** einfach erneut ausführen. Die Quellen werden höchstens einmal pro Tag
neu geklont, `--fresh` erzwingt es sofort.

### Passende Web-Version

Ist `JELLYFIN_SERVER_URL` gesetzt, fragt das Script die Server-Version ab
(`/System/Info/Public`) und baut den passenden Branch, z. B. Server `10.10.7` → `release-10.10.z`.
Gibt es den Branch (noch) nicht, wird `master` gebaut. Mit `JELLYFIN_WEB_REF` lässt sich
ein Branch/Tag fest vorgeben.

## Zertifikate

> ⚠️ **Wichtig: Ordner `certificates/` sichern!**
>
> Beim ersten Lauf erzeugt das Script ein Signier-Zertifikat mit zufälligem Passwort:
>
> | Datei | Inhalt |
> |---|---|
> | `certificates/author.p12` | das Zertifikat, mit dem die App signiert wird |
> | `certificates/password.txt` | das Passwort dazu – wird bei jedem Lauf automatisch gelesen |
>
> Das Passwort muss man sich nicht merken, aber **beide Dateien gehören zusammen** und
> sollten gesichert werden (Backup, Passwortmanager o. ä.). Sie stehen in `.gitignore` und
> dürfen nicht ins Repository.

**Warum?** Der TV merkt sich bei der Installation das Zertifikat. Updates müssen mit demselben
Zertifikat signiert sein, sonst meldet der TV `Author certificate not match`.

**Was passiert, wenn der Ordner verloren geht?** Nichts geht kaputt, aber: Mit `AUTO_REINSTALL=1`
(Default) deinstalliert das Script die alte App und installiert sie neu – der Server-Login und
die Einstellungen der App gehen dabei verloren. Mit `AUTO_REINSTALL=0` (oder wenn das automatische
Entfernen scheitert) bricht das Update ab.

**Lösung in jedem Fall:** Jellyfin am TV einfach löschen und das Script erneut ausführen –
die App wird dann frisch mit dem aktuellen Zertifikat installiert:

1. Am TV: **Home → Apps → Einstellungen (Zahnrad)** – oder auf der Jellyfin-Kachel
   die Navigationstaste nach unten drücken bzw. gedrückt halten.
2. **Jellyfin** auswählen → **Löschen**.
3. `install.sh` / `install.cmd` erneut ausführen und in der App Server und Login neu eingeben.

Das Script zeigt bei jedem Lauf einen gekürzten SHA-256-Fingerprint des Zertifikats an – so lässt
sich erkennen, ob nach einer Wiederherstellung wieder dasselbe Zertifikat verwendet wird.

### Samsung-Zertifikat (nur falls der TV das Standard-Zertifikat ablehnt)

Manche neueren TVs verweigern die Installation mit dem normalen Tizen-Zertifikat.
Dann einmalig ein **Samsung-Zertifikat** erstellen (Tizen Studio → Certificate Manager →
Samsung, mit Samsung-Account und der DUID des TVs) und folgende Dateien nach `certificates/` legen:

| Datei | Herkunft |
|---|---|
| `author.p12` | `~/SamsungCertificate/<Profil>/author.p12` |
| `distributor.p12` | `~/SamsungCertificate/<Profil>/distributor.p12` |
| `device-profile.xml` | aus demselben Ordner – wird automatisch auf den TV übertragen |

Passwörter in `config.env` als `CERT_PASSWORD` (und ggf. `DISTRIBUTOR_PASSWORD`) eintragen,
`certificates/password.txt` vorher löschen. Das Erstellen des Samsung-Zertifikats selbst
lässt sich nicht automatisieren, da es einen Browser-Login bei Samsung erfordert.

## Fehlerbehebung

| Meldung | Lösung |
|---|---|
| `Port 26101 ... NICHT erreichbar` | TV nach Aktivieren des Developer Mode **kalt** neu starten (Netzstecker 30 s ziehen); Firewall/VLAN prüfen. |
| `Port 26101 ist offen, aber der TV lehnt ab` | Am TV ist bei „Host PC IP“ die falsche IP eingetragen – häufigster Fehler: die IP des TVs selbst. Richtig ist die IP des Rechners mit Docker, die das Skript als „Am TV als Host PC IP eintragen“ anzeigt. Danach TV kalt neu starten. |
| `Keine Verbindung zum TV` | „Host PC IP“ am TV prüfen (IP des Rechners mit Docker, **nicht** die des TVs), TV kalt neu starten, Firewall/VLAN zwischen Rechner und TV prüfen (Port 26101). |
| `install failed[118, -11] ... certificate not match` | Wird mit `AUTO_REINSTALL=1` automatisch gelöst; sonst Jellyfin am TV löschen (Apps → Einstellungen → Jellyfin → Löschen) und Script erneut ausführen. |
| `install failed[118, -12]` / Zertifikat abgelehnt | Samsung-Zertifikat verwenden (siehe oben). |
| Build bricht mit `JavaScript heap out of memory` / Exit 137 ab | Docker mehr RAM geben (Docker Desktop → Settings → Resources, mind. 6–8 GB). |
| `ulimit`-/`library initialization failed` | ist per `--ulimit nofile=1024:65536` bereits gesetzt; ggf. Docker aktualisieren. |
| App-Version passt nicht zum Server | `JELLYFIN_SERVER_URL` setzen oder `JELLYFIN_WEB_REF` fest angeben, dann `--fresh`. |
| Apple-Silicon / ARM-Host | läuft über `--platform linux/amd64` (Emulation, langsamer). |

## Dateien

| Datei | Zweck |
|---|---|
| `Dockerfile` | Multi-Stage-Build (Web-Build + Tizen-CLI) |
| `entrypoint.sh` | Signieren, Packen, Verbinden, Installieren im Container |
| `install.sh` | Wrapper für Linux/macOS |
| `install.ps1` / `install.cmd` | Wrapper für Windows |
| `config.env.example` | Vorlage für die Einstellungen |
| `CHANGELOG.md` | Änderungsprotokoll |

Basis-Image für die Tizen-CLI: [`vitalets/tizen-webos-sdk`](https://github.com/vitalets/docker-tizen-webos-sdk).
