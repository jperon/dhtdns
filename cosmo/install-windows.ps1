#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installe dhtdns (APE Cosmopolitan) sur un poste Windows 11.

.DESCRIPTION
    Copie le binaire dans C:\dhtdns, écrit config.toml, run.cmd et la clé de
    groupe, puis installe une tâche planifiée `dhtdns` au démarrage, une règle
    de pare-feu UDP 5354 et une règle NRPT pour la zone .y.

    Le script est idempotent : le relancer ne casse rien et ne duplique rien.

.PARAMETER Binary
    Chemin de dhtdns.com. Par défaut, le binaire placé à côté du script.

.PARAMETER InstallDir
    Répertoire d'installation. Par défaut C:\dhtdns. Tout en dérive.

.PARAMETER Name
    Nom du nœud et de l'hôte publié. Par défaut, le nom de la machine en
    minuscules.

.PARAMETER Peers
    Adresses de démarrage, au format "[adresse]:port". Plusieurs pairs se
    passent séparés par des virgules dans une seule chaîne, car -File ne
    transmet pas de tableau : -Peers "[adresse1]:5354,[adresse2]:5354".

.PARAMETER PskFile
    Fichier contenant la clé de groupe (64 caractères hexadécimaux).

.PARAMETER Psk
    Clé de groupe fournie directement (64 caractères hexadécimaux).

.PARAMETER Interface
    Interface Yggdrasil dont l'adresse est publiée. Par défaut Yggdrasil.

.PARAMETER Zone
    Zone DNS locale. Par défaut y.

.PARAMETER Force
    Réécrire config.toml s'il existe déjà. Sans ce paramètre, un config.toml
    existant est conservé tel quel.

.PARAMETER Uninstall
    Supprimer la tâche planifiée, la règle de pare-feu et la règle NRPT.
    Ne supprime pas le répertoire d'installation.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install-windows.ps1 -Name peron-win -Peers "[200:81c7:7b37:a83a:da61:ba72:d4e6:cfe7]:5354" -PskFile C:\tmp\psk

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install-windows.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [string]$Binary,
    [string]$InstallDir = 'C:\dhtdns',
    [string]$Name = $env:COMPUTERNAME.ToLower(),
    [string[]]$Peers = @(),
    [string]$PskFile,
    [string]$Psk,
    [string]$Interface = 'Yggdrasil',
    [string]$Zone = 'y',
    [switch]$Force,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

# `powershell -File` ne construit pas de tableau : -Peers arrive en une seule
# chaîne. On la découpe sur les virgules et on normalise les espaces.
$Peers = @($Peers | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$TaskName = 'dhtdns'
$FirewallName = 'dhtdns DHT (UDP 5354)'
$DhtPort = 5354
$StateDir = 'state'
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

function Write-PlainAscii {
    param([string]$Path, [string]$Text)
    $crlf = $Text -replace "`r?`n", "`r`n"
    [IO.File]::WriteAllText($Path, $crlf, [System.Text.Encoding]::ASCII)
}

function Remove-NrptRule {
    param([string]$Ns)
    # Remove-DnsClientNrptRule n'accepte ni -Namespace ni l'objet par le
    # pipeline (EndProcessing lève une NullReferenceException) : il faut passer
    # -Name et -Force, donc énumérer les règles d'abord.
    Get-DnsClientNrptRule -ErrorAction SilentlyContinue |
        Where-Object { $_.Namespace -eq $Ns } |
        ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force }
}

function Stop-DhtdnsRunning {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    }
    # Le processus s'appelle dhtdns.com, pas dhtdns.
    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^dhtdns' } |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

if ($Uninstall) {
    Stop-DhtdnsRunning
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "Tâche planifiée '$TaskName' supprimée."
    } else {
        Write-Host "Aucune tâche planifiée '$TaskName'."
    }
    Get-NetFirewallRule -DisplayName $FirewallName -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule
    Write-Host "Règle de pare-feu '$FirewallName' supprimée."
    Remove-NrptRule ".$Zone"
    Write-Host "Règles NRPT '.$Zone' supprimées."
    Write-Host "Le répertoire $InstallDir n'est PAS supprimé : clé de groupe et node.id y restent."
    exit 0
}

if (-not $Binary) {
    $Binary = Join-Path $PSScriptRoot 'dhtdns.com'
}
if (-not (Test-Path -LiteralPath $Binary)) {
    throw "Binaire introuvable : $Binary"
}
$Binary = (Resolve-Path -LiteralPath $Binary).Path

Stop-DhtdnsRunning

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $StateDir) | Out-Null

$target = Join-Path $InstallDir 'dhtdns.com'
Copy-Item -LiteralPath $Binary -Destination $target -Force
Write-Host "Binaire installé : $target"

$pskPath = Join-Path $InstallDir 'psk'
$key = $null
$keyIsNew = $false
if ($Psk) {
    $key = $Psk.Trim()
} elseif ($PskFile) {
    $key = ([IO.File]::ReadAllText($PskFile)).Trim()
} elseif (Test-Path -LiteralPath $pskPath) {
    $key = ([IO.File]::ReadAllText($pskPath)).Trim()
    Write-Host 'Clé de groupe existante conservée.'
} else {
    $key = (( & $target keygen ) | Out-String).Trim()
    $keyIsNew = $true
}
if ($key -notmatch '^[0-9a-fA-F]{64}$') {
    throw 'Clé de groupe invalide : 64 caractères hexadécimaux attendus.'
}
if ($keyIsNew -or $Psk -or $PskFile) {
    Write-Utf8NoBom $pskPath $key
    icacls $pskPath /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
    Write-Host "Clé de groupe écrite : $pskPath"
}
if ($keyIsNew) {
    Write-Warning 'Nouvelle clé de groupe générée. Elle est différente de celle des autres nœuds du groupe : copiez-la sur les autres nœuds.'
}

$address = Get-NetIPAddress -InterfaceAlias $Interface -AddressFamily IPv6 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -match '^[23][0-9a-fA-F]{2}:' } |
    Select-Object -First 1 -ExpandProperty IPAddress
if (-not $address) {
    throw "Aucune adresse Yggdrasil (200::/7) trouvée sur l'interface '$Interface'. Yggdrasil est-il installé et actif ?"
}

$dirSlash = $InstallDir -replace '\\', '/'
$configPath = Join-Path $InstallDir 'config.toml'
if ((Test-Path -LiteralPath $configPath) -and -not $Force) {
    Write-Host "config.toml déjà présent, conservé tel quel (-Force pour le réécrire) : $configPath"
} else {
    if ($Peers) {
        $peerLine = "peers = [ $(($Peers | ForEach-Object { '"' + $_ + '"' }) -join ', ') ]"
    } else {
        $peerLine = 'peers = []'
    }
    $toml = @"
[node]
name = "$Name"
address = "$address"
listen = "::"
port = $DhtPort
state_dir = "$dirSlash/$StateDir"
id_file = "$dirSlash/$StateDir/node.id"
if_name = "$Interface"

[group]
psk_file = "$dirSlash/psk"
$peerLine

[dns]
listen = "127.0.0.1"
port = 53
zone = "$Zone"
ttl = 300

[host]
name = "$Name"
"@
    Write-Utf8NoBom $configPath $toml
    Write-Host "config.toml écrit : $configPath"
}

$runCmd = Join-Path $InstallDir 'run.cmd'
$run = @"
@echo off
cd /d "$InstallDir"
:loop
"$target" run --config "$configPath" >> "$InstallDir\out.log" 2>> "$InstallDir\err.log"
echo %date% %time% dhtdns sorti, code %errorlevel% >> "$InstallDir\err.log"
timeout /t 5 /nobreak >nul
goto loop
"@
Write-PlainAscii $runCmd $run
Write-Host "run.cmd écrit : $runCmd"

$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"$runCmd`"" -WorkingDirectory $InstallDir
$trigger = New-ScheduledTaskTrigger -AtStartup
$trigger.Delay = 'PT30S'
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Write-Host "Tâche planifiée '$TaskName' enregistrée (SYSTEM, démarrage, délai 30 s)."

Get-NetFirewallRule -DisplayName $FirewallName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName $FirewallName -Direction Inbound -Action Allow -Protocol UDP -LocalPort $DhtPort -Profile Any | Out-Null
Write-Host "Règle de pare-feu '$FirewallName' ajoutée."

Remove-NrptRule ".$Zone"
Add-DnsClientNrptRule -Namespace ".$Zone" -NameServers '127.0.0.1'
Clear-DnsClientCache
Write-Host "Règle NRPT '.$Zone' vers 127.0.0.1 ajoutée."

Start-ScheduledTask -TaskName $TaskName
Write-Host "Tâche '$TaskName' démarrée, attente du DNS local sur 127.0.0.1:53..."

$ready = $false
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 1
    # La socket dual-stack apparaît en `::ffff:127.0.0.1`, pas en `127.0.0.1`.
    $ep = Get-NetUDPEndpoint -LocalPort 53 -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalAddress -match '^(127\.0\.0\.1|::ffff:127\.0\.0\.1)$' }
    if ($ep) { $ready = $true; break }
}
if (-not $ready) {
    Write-Warning "127.0.0.1:53 n'est pas encore écouté après 20 s. Voir $InstallDir\err.log."
}

$state = (Get-ScheduledTask -TaskName $TaskName).State
$proc = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^dhtdns' }
Write-Host ''
Write-Host 'Résumé :'
Write-Host "  tâche '$TaskName'   : $state"
Write-Host "  processus           : $(@($proc).Count) -> $(@($proc | ForEach-Object { $_.Name }) -join ', ')"
Write-Host "  adresse Yggdrasil   : $address"
Write-Host "  hôte publié         : $Name.$Zone"
Write-Host "  journaux            : $InstallDir\out.log, $InstallDir\err.log"
