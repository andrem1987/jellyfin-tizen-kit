<#
  Jellyfin für Samsung Tizen bauen und auf den TV installieren (Windows)

    .\install.cmd                  # nutzt config.env (Doppelklick genügt)
    .\install.cmd 192.168.1.50     # TV-IP direkt angeben
    .\install.cmd --build-only     # nur output\Jellyfin.wgt bauen
    .\install.cmd --fresh          # Docker-Cache ignorieren, alles neu bauen
#>
$ErrorActionPreference = 'Stop'
Set-Location -Path $PSScriptRoot

$Image     = 'jellyfin-tizen-kit:local'
$Fresh     = $false
$BuildOnly = $false
$ArgIp     = ''

foreach ($a in $args) {
    switch ($a) {
        '--fresh'      { $Fresh = $true }
        '--build-only' { $BuildOnly = $true }
        default        { $ArgIp = "$a" }
    }
}

# config.env laden (KEY=VALUE)
$cfg = @{}
if (Test-Path 'config.env') {
    foreach ($line in Get-Content 'config.env') {
        $l = $line.Trim()
        if ($l -eq '' -or $l.StartsWith('#')) { continue }
        $i = $l.IndexOf('=')
        if ($i -lt 1) { continue }
        $k = $l.Substring(0, $i).Trim()
        $v = $l.Substring($i + 1).Trim().Trim('"').Trim("'")
        $cfg[$k] = $v
    }
}
function Get-Cfg([string]$name, [string]$default = '') {
    $envVal = [Environment]::GetEnvironmentVariable($name)
    if ($envVal) { return $envVal }
    if ($cfg.ContainsKey($name) -and $cfg[$name]) { return $cfg[$name] }
    return $default
}

$TvIp = if ($ArgIp) { $ArgIp } else { Get-Cfg 'TV_IP' }
if ($BuildOnly) { $TvIp = '' }

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Error 'Docker ist nicht installiert: https://www.docker.com/products/docker-desktop/'
}
$ErrorActionPreference = 'Continue'
docker info *> $null
$ErrorActionPreference = 'Stop'
if ($LASTEXITCODE -ne 0) { Write-Error 'Docker Desktop läuft nicht – bitte starten und erneut ausführen.' }

if (-not $TvIp -and -not $BuildOnly) {
    $TvIp = Read-Host 'IP-Adresse des Samsung-TVs (leer = nur bauen)'
}

# --- IP dieses PCs ermitteln, ueber die der TV erreicht wird ("Host PC IP") ---
$HostIp = ''
if ($TvIp) {
    try {
        $HostIp = (Find-NetRoute -RemoteIPAddress $TvIp -ErrorAction Stop |
                   Where-Object { $_.IPAddress } | Select-Object -First 1).IPAddress
    } catch { $HostIp = '' }
    $shown = if ($HostIp) { $HostIp } else { '<IP dieses PCs, siehe ipconfig>' }
    Write-Host ''
    Write-Host "  IP des TVs (TV_IP):                     $TvIp"
    Write-Host "  Am TV im Developer Mode als Host PC IP: $shown" -ForegroundColor Yellow
    Write-Host '  (NICHT die IP des TVs eintragen! Danach TV kalt neu starten.)' -ForegroundColor Yellow
    Write-Host ''
}

# --- passende jellyfin-web Version zur Server-Version ermitteln ---
$WebRef    = Get-Cfg 'JELLYFIN_WEB_REF'
$ServerUrl = Get-Cfg 'JELLYFIN_SERVER_URL'
if (-not $WebRef -and $ServerUrl) {
    Write-Host "==> Ermittle Jellyfin-Server-Version von $ServerUrl"
    try {
        $info = Invoke-RestMethod -Uri ($ServerUrl.TrimEnd('/') + '/System/Info/Public') -TimeoutSec 10
        if ($info.Version -match '^(\d+\.\d+)') {
            $WebRef = "release-$($Matches[1]).z"
            Write-Host "    Server $($info.Version) -> jellyfin-web Branch $WebRef"
        }
    } catch {
        Write-Warning 'Server nicht erreichbar – verwende master'
    }
}
if (-not $WebRef) { $WebRef = 'master' }
$TizenRef = Get-Cfg 'JELLYFIN_TIZEN_REF' 'master'

$buildFlags = @('--pull', '--platform', 'linux/amd64')
$nodeVersion = Get-Cfg 'NODE_VERSION'
if ($nodeVersion) { $buildFlags += @('--build-arg', "NODE_VERSION=$nodeVersion") }
if ($Fresh) { $buildFlags += '--no-cache' }
$cacheBust = Get-Date -Format 'yyyyMMdd'

Write-Host "==> Baue Image (jellyfin-web: $WebRef, jellyfin-tizen: $TizenRef)"
docker build @buildFlags `
    --build-arg "JELLYFIN_WEB_REF=$WebRef" `
    --build-arg "JELLYFIN_TIZEN_REF=$TizenRef" `
    --build-arg "CACHE_BUST=$cacheBust" `
    -t $Image .
if ($LASTEXITCODE -ne 0) { Write-Error 'docker build fehlgeschlagen.' }

New-Item -ItemType Directory -Force -Path 'certificates', 'output' | Out-Null
$certDir = (Resolve-Path 'certificates').Path
$outDir  = (Resolve-Path 'output').Path

$runArgs = @(
    'run', '--rm', '-it', '--platform', 'linux/amd64',
    '--network', (Get-Cfg 'DOCKER_NETWORK' 'bridge'),
    '--ulimit', 'nofile=1024:65536',
    '-v', "${certDir}:/certificates",
    '-v', "${outDir}:/output",
    '-e', "CERT_PASSWORD=$(Get-Cfg 'CERT_PASSWORD')",
    '-e', "DISTRIBUTOR_PASSWORD=$(Get-Cfg 'DISTRIBUTOR_PASSWORD')",
    '-e', "AUTO_REINSTALL=$(Get-Cfg 'AUTO_REINSTALL' '1')",
    '-e', "LAUNCH_AFTER_INSTALL=$(Get-Cfg 'LAUNCH_AFTER_INSTALL' '1')",
    '-e', "HOST_IP=$HostIp",
    $Image
)
if ($TvIp) { $runArgs += $TvIp }

Write-Host '==> Starte Signieren/Installation'
& docker @runArgs
exit $LASTEXITCODE
