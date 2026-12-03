# Changelog

Alle nennenswerten Änderungen an diesem Projekt werden hier dokumentiert.
Format angelehnt an [Keep a Changelog](https://keepachangelog.com/de/1.1.0/),
Versionierung nach [Semantic Versioning](https://semver.org/lang/de/).

## [Unreleased]

## [1.0.10] - 2026-12-03

### Geändert
- Bei Zertifikatskonflikt, der nicht automatisch gelöst werden kann (`AUTO_REINSTALL=0` oder
  Deinstallation fehlgeschlagen), erklärt ein Hinweiskasten jetzt, wie man Jellyfin am TV löscht
  und anschließend neu installiert.
- Der Hinweis beim Erzeugen eines neuen Zertifikats nennt das manuelle Löschen als Notlösung.
- README: Schritt-für-Schritt-Anleitung zum Löschen der App am TV im Abschnitt „Zertifikate“ und
  in der Fehlerbehebung.

## [1.0.9] - 2026-12-03

### Geändert
- Hinweis zum Sichern des Signier-Zertifikats deutlich hervorgehoben:
  - auffälliger Hinweiskasten, wenn ein neues Zertifikat erzeugt wird, mit Erklärung der Folgen
    (Neuinstallation inkl. Verlust von Server-Login/Einstellungen, falls der Ordner verloren geht),
  - Erinnerung am Ende des Laufs,
  - gekürzter SHA-256-Fingerprint des Zertifikats bei jedem Lauf,
  - bei Zertifikatskonflikt Hinweis auf die mögliche Ursache.
- README: Abschnitt „Zertifikate“ mit Warnkasten, Tabelle der beiden Dateien und den Folgen eines Verlusts.

## [1.0.8] - 2026-12-03

### Geändert
- Deutlichere Unterscheidung zwischen **IP des TVs** (`TV_IP`) und **IP des Rechners mit Docker**
  (am TV als „Host PC IP“ einzutragen) – häufiger Fehler war, am TV die eigene TV-IP einzutragen.
  - `install.sh`/`install.ps1` ermitteln die IP des Rechners, über die der TV erreicht wird
    (`ip route get` bzw. `Find-NetRoute`), und zeigen vor dem Start an, was am TV einzutragen ist.
  - Die ermittelte IP wird als `HOST_IP` an den Container übergeben und in den Fehlermeldungen
    konkret genannt, inkl. Schritt-für-Schritt-Korrektur.
  - README: Tabelle „zwei verschiedene IP-Adressen“, Beispiel und Warnhinweis;
    `config.env.example` mit Hinweis bei `TV_IP`.

## [1.0.7] - 2026-12-03

### Geändert
- `install.sh` startet den Container unter Linux standardmäßig mit `--network host`, damit die
  Verbindung beim TV mit der LAN-IP des Docker-Hosts ankommt (= „Host PC IP“ im Developer Mode).
  Über `DOCKER_NETWORK` in `config.env` änderbar; Windows-Default bleibt `bridge`.
- Verbindungsaufbau zum TV deutlich gesprächiger: TCP-Check auf Port 26101, Ausgabe von
  `sdb connect`, Anzeige der lokalen IPs und gezielte Hinweise je nach Fehlerbild
  (Port zu vs. Verbindung abgelehnt).
- README: Fehlerbehebung um die beiden Verbindungsfälle ergänzt.

## [1.0.6] - 2026-12-03

### Behoben
- Signieren schlug mit `NullPointerException` in `ConsolePrompter.password` fehl: Klartext-Passwörter
  in `profiles.xml` akzeptiert die Tizen-CLI nicht und will sie interaktiv abfragen.
  Neues Verfahren: Das funktionierende Profil des Basis-Images (`dev`, verschlüsseltes Passwort
  `developer`) wird als Vorlage genutzt; Autor- und ggf. Distributor-Zertifikat werden temporär mit
  diesem Passwort im Legacy-Format neu verpackt und im Profil eingesetzt.
  Die Dateien in `certificates/` bleiben unverändert.

## [1.0.5] - 2026-12-03

### Behoben
- Weiterhin `Invaild password` beim Signieren, obwohl Zertifikat und Passwort korrekt waren:
  Die von `tizen security-profiles add` verschlüsselt abgelegten Passwörter konnte die CLI im
  Container nicht wieder entschlüsseln. Das Security-Profil (`jellyfin-kit-profiles.xml`) wird
  jetzt direkt mit Klartext-Passwörtern geschrieben und per `cli-config profiles.path` aktiviert.

### Geändert
- Passwörter von Autor- und Distributor-Zertifikat werden vor dem Signieren per OpenSSL geprüft.
- Standard-Distributor-Zertifikat wird direkt im Tizen-Studio-Verzeichnis gesucht.
- Warnung, wenn `/certificates` nicht als Volume eingebunden ist (Zertifikat ginge sonst verloren).

## [1.0.4] - 2026-12-03

### Behoben
- `tizen package` brach mit `CertificationException: Invaild password` ab: Neuere Java-Versionen
  erzeugen `.p12`-Dateien im modernen PKCS12-Format (PBES2/AES-256, MAC SHA-256), das die
  Signierbibliothek der Tizen-CLI nicht lesen kann.
  - Neue Autor-Zertifikate werden mit `-Dkeystore.pkcs12.legacy` im alten Format erzeugt.
  - Vorhandene `author.p12`/`distributor.p12` im modernen Format werden automatisch per OpenSSL
    ins Legacy-Format (3DES, MAC SHA-1) umgewandelt; das Original bleibt als `*.p12.orig` erhalten.
  - Ein tatsächlich falsches Passwort wird jetzt vor dem Signieren eindeutig gemeldet.

### Geändert
- `openssl` wird im Image installiert, falls es im Basis-Image fehlt.

## [1.0.3] - 2026-12-03

### Behoben
- `tizen package` schlug fehl, weil die CLI das neue Security-Profil nicht kannte:
  nach `security-profiles add` wird jetzt `tizen cli-config "profiles.path=…"` auf die
  geschriebene `profiles.xml` gesetzt.
- Im Basis-Image liegt Tizen Studio unter `/tizen-studio`, das Standard-Distributor-Zertifikat
  wird aber unter `$HOME/tizen-studio` erwartet – es wird jetzt ein Symlink angelegt.

### Geändert
- Im Profil referenzierte Zertifikatsdateien werden auf Existenz geprüft.
- `cli.log` wird auch unter `/tizen-studio`, `/tmp` und im Arbeitsverzeichnis gesucht.

## [1.0.2] - 2026-12-03

### Geändert
- `tizen security-profiles add` zeigt seine Ausgabe; anschließend wird geprüft, ob das
  Profil wirklich existiert (die Tizen-CLI liefert auch bei Fehlern oft Exit-Code 0).
- Schlägt das Anlegen des Profils oder `tizen package` fehl, werden die letzten 60 Zeilen
  von `tools/ide/cli.log` ausgegeben, damit die eigentliche Ursache sichtbar ist.
- Ausgabe von Tizen-CLI-Pfad, Benutzer und `HOME` zur Diagnose.

## [1.0.1] - 2026-12-03

### Behoben
- Web-Build brach mit `EBADENGINE` ab: `jellyfin-web` (master, 13.x) verlangt Node >= 24 und npm >= 11.
  Der Build nutzt jetzt standardmäßig `node:24-bookworm`.

### Hinzugefügt
- `NODE_VERSION` lässt sich in `config.env` bzw. als Umgebungsvariable überschreiben
  (wird von `install.sh` und `install.ps1` als Build-Argument weitergegeben).

## [1.0.0] - 2026-12-03

### Hinzugefügt
- Multi-Stage-`Dockerfile`: baut `jellyfin-web` (Node 22, `USE_SYSTEM_FONTS=1`) und daraus
  `www/` von `jellyfin-tizen`; zweite Stufe auf Basis von `vitalets/tizen-webos-sdk` mit Tizen-CLI und `sdb`.
- Fallback auf `master`, wenn der gewünschte `jellyfin-web`-Branch nicht existiert.
- `.buildinfo` mit gebautem Branch, Commit und Version von `jellyfin-web` und `jellyfin-tizen`.
- `entrypoint.sh` im Container:
  - erzeugt beim ersten Lauf ein Tizen-Autor-Zertifikat und speichert es dauerhaft in `certificates/`,
  - unterstützt eigene/Samsung-Zertifikate (`author.p12`, `distributor.p12`, `device-profile.xml`),
  - signiert und packt `Jellyfin.wgt` und legt es unter `output/` ab,
  - verbindet sich per `sdb` mit dem TV (mit Wiederholungen und Hinweisen bei Fehlern),
  - installiert die App, bei `certificate not match` optional mit automatischer Neuinstallation (`AUTO_REINSTALL`),
  - startet die App nach der Installation (`LAUNCH_AFTER_INSTALL`),
  - reiner Build-Modus ohne TV-IP.
- Wrapper `install.sh` (Linux/macOS/WSL) sowie `install.ps1` + `install.cmd` (Windows) mit
  `--build-only` und `--fresh`.
- Automatische Wahl des `jellyfin-web`-Branches anhand der Server-Version (`JELLYFIN_SERVER_URL`),
  überschreibbar per `JELLYFIN_WEB_REF`.
- Tägliches Cache-Busting, damit Updates der Quellen ohne `--no-cache` ankommen.
- `config.env.example`, `README.md` mit TV-Vorbereitung, Zertifikaten und Fehlerbehebung.
- `.gitattributes` (LF für Shell-Skripte, CRLF für Windows-Skripte), `.gitignore`, `.dockerignore`.

[Unreleased]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.10...HEAD
[1.0.10]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.9...v1.0.10
[1.0.9]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.8...v1.0.9
[1.0.8]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.7...v1.0.8
[1.0.7]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.6...v1.0.7
[1.0.6]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.5...v1.0.6
[1.0.5]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.4...v1.0.5
[1.0.4]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.3...v1.0.4
[1.0.3]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.2...v1.0.3
[1.0.2]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/andrem1987/jellyfin-tizen-kit/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/andrem1987/jellyfin-tizen-kit/releases/tag/v1.0.0
