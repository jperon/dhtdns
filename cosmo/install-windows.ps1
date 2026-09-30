#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installe dhtdns (APE Cosmopolitan) sur un poste Windows 11.

.DESCRIPTION
    Copie le binaire et le wrapper WinSW dans C:\dhtdns, écrit config.toml, la
    clé de groupe et le XML de service, puis enregistre le service Windows
    `dhtdns` (démarrage automatique retardé, dépend de Yggdrasil, relance en
    cas d'échec), une règle de pare-feu UDP 5354 et une règle NRPT pour la zone
    .y.

    Le script est idempotent : le relancer ne casse rien et ne duplique rien.

    Les postes installés par l'ancien mécanisme (tâche planifiée `dhtdns` qui
    lançait run.cmd en boucle) sont migrés : la tâche est arrêtée et supprimée,
    sinon elle se disputerait le port 5354 avec le service.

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

.PARAMETER WinswFile
    Wrapper WinSW à installer. Par défaut, `dhtdns-service.exe` ou `winsw.exe`
    placé à côté du script (sortie de `nix build .#winsw`).

.PARAMETER Uninstall
    Désenregistrer le service et la tâche planifiée `dhtdns` s'il en reste une,
    supprimer la règle de pare-feu et la règle NRPT. Ne supprime pas le
    répertoire d'installation.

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
    [string]$WinswFile,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
# Le code de sortie des sous-commandes WinSW est lu explicitement : on ne veut
# pas qu'un échec soit transformé en exception avant le contrôle.
$PSNativeCommandUseErrorActionPreference = $false

# `powershell -File` ne construit pas de tableau : -Peers arrive en une seule
# chaîne. On la découpe sur les virgules et on normalise les espaces.
$Peers = @($Peers | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$ServiceId = 'dhtdns'
# WinSW exige que le XML porte exactement le nom du binaire sans extension,
# et qu'il soit dans le même répertoire.
$WrapperName = 'dhtdns-service'
$TaskName = 'dhtdns'
$FirewallName = 'dhtdns DHT (UDP 5354)'
$DhtPort = 5354
$StateDir = 'state'
$LogDir = 'logs'
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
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

# Tous les chemins dérivent de $InstallDir. WinSW ne comprend pas les
# métacaractères XML : un répertoire contenant `&` (ou `<`, `>`) produirait un
# XML mal formé.
function New-ServiceXml {
    param([Parameter(Mandatory = $true)][string]$InstallDir)
    $esc = { param([string]$s) [System.Security.SecurityElement]::Escape($s) }
    $executable = Join-Path $InstallDir 'dhtdns.com'
    $config = Join-Path $InstallDir 'config.toml'
    $logs = Join-Path $InstallDir $LogDir
    # Les guillemets autour du chemin protègent les répertoires avec espaces.
    $arguments = 'run --config "{0}"' -f $config
    @"
<service>
  <id>$ServiceId</id>
  <name>$ServiceId</name>
  <description>DNS pair-à-pair sur Yggdrasil (zone $Zone)</description>
  <executable>$( & $esc $executable )</executable>
  <arguments>$( & $esc $arguments )</arguments>
  <workingdirectory>$( & $esc $InstallDir )</workingdirectory>
  <startmode>Automatic</startmode>
  <delayedAutoStart>true</delayedAutoStart>
  <depend>Yggdrasil</depend>
  <onfailure action="restart" delay="5 sec"/>
  <resetfailure>1 hour</resetfailure>
  <stoptimeout>10 sec</stoptimeout>
  <logpath>$( & $esc $logs )</logpath>
  <log mode="roll-by-size">
    <sizeThreshold>10240</sizeThreshold>
    <keepFiles>5</keepFiles>
  </log>
</service>
"@
}

function Invoke-ServiceWrapper {
    param([string]$Path, [string]$Verb)
    # Sous Windows PowerShell 5.1, la redirection `2>&1` d'une commande native
    # qui écrit sur stderr produit un ErrorRecord : avec
    # $ErrorActionPreference = 'Stop' l'appel lève une exception terminante
    # et $LASTEXITCODE devient illisible — exactement le cas où WinSW échoue.
    # L'assignation crée une variable locale à la fonction : la préférence du
    # script n'est pas modifiée, et le finally rétablit la valeur locale même
    # si l'appel natif lève une exception.
    $ErrorActionPreference = 'Continue'
    try {
        $output = (& $Path $Verb 2>&1 | Out-String).Trim()
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = 'Stop'
    }
    [pscustomobject]@{ Code = $code; Output = $output }
}

function Get-DhtdnsService {
    Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
}

function Remove-LegacyScheduledTask {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) { return $false }
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false | Out-Null
    return $true
}

function Wait-ServiceStopped {
    param([string]$Name, [int]$TimeoutSeconds = 30)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $service = Get-DhtdnsService
        if (-not $service -or $service.Status -eq 'Stopped') { return $true }
        Start-Sleep -Milliseconds 500
    }
    Write-Warning "Le service '$Name' est toujours '$((Get-DhtdnsService).Status)' après $TimeoutSeconds s : arrêt incomplet."
    return $false
}

function Wait-ProcessGone {
    param([string]$Name, [int]$TimeoutSeconds = 10)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-Process -Name $Name -ErrorAction SilentlyContinue)) { return }
        Start-Sleep -Milliseconds 250
    }
}

function Stop-DhtdnsRunning {
    param([string]$Dir)
    $wrapper = Join-Path $Dir "$WrapperName.exe"
    if ((Test-Path -LiteralPath $wrapper) -and (Get-DhtdnsService)) {
        # `stop` est asynchrone (il demande l'arrêt au SCM et rend la main) :
        # `stopwait` attend l'arrêt réel, sinon `uninstall` ou `start` tout de
        # suite tomberait sur un service en 'stop pending'.
        $r = Invoke-ServiceWrapper $wrapper 'stopwait'
        if ($r.Output) { Write-Host $r.Output }
        # La valeur de retour est consommée ici : sans `$null =`, le $true
        # partirait sur la sortie et s'afficherait chez l'utilisateur.
        $null = Wait-ServiceStopped $ServiceId
    }
    # Reste éventuel : le démon `dhtdns.com` resté orphelin (ancien run.cmd,
    # ou arrêt incomplet). Le processus hôte `dhtdns-service.exe` n'est jamais
    # tué hors du SCM : c'est lui qui l'arrête.
    $orphan = Get-Process -Name 'dhtdns.com' -ErrorAction SilentlyContinue
    if ($orphan) {
        $orphan | Stop-Process -Force -ErrorAction SilentlyContinue
        Wait-ProcessGone 'dhtdns.com'
    }
}

if ($Uninstall) {
    if (Remove-LegacyScheduledTask) {
        Write-Host "Tâche planifiée '$TaskName' supprimée."
    } else {
        Write-Host "Aucune tâche planifiée '$TaskName'."
    }
    Stop-DhtdnsRunning $InstallDir
    $wrapper = Join-Path $InstallDir "$WrapperName.exe"
    if (Test-Path -LiteralPath $wrapper) {
        # Stop-DhtdnsRunning vient d'arrêter le service ; un `stop` sur un
        # service déjà arrêté peut rendre un code non nul, on ne conditionne donc
        # pas le désenregistrement à son code de sortie.
        $r = Invoke-ServiceWrapper $wrapper 'uninstall'
        if ($r.Output) { Write-Host $r.Output }
        if ($r.Code -eq 0) {
            Write-Host "Service '$ServiceId' désenregistré."
        } else {
            Write-Warning "'$WrapperName.exe uninstall' a rendu le code $($r.Code) : le service reste enregistré."
        }
    } else {
        Write-Host "Wrapper WinSW absent ($wrapper) : désenregistrement impossible."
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

if (-not $WinswFile) {
    foreach ($candidate in @("$WrapperName.exe", 'winsw.exe')) {
        $guess = Join-Path $PSScriptRoot $candidate
        if (Test-Path -LiteralPath $guess) {
            $WinswFile = $guess
            break
        }
    }
}
if (-not $WinswFile -or -not (Test-Path -LiteralPath $WinswFile)) {
    throw "Wrapper WinSW introuvable. Passez -WinswFile, ou copiez dhtdns-service.exe (ou winsw.exe, sortie de 'nix build .#winsw') à côté du script. Cherché dans $PSScriptRoot."
}
$WinswFile = (Resolve-Path -LiteralPath $WinswFile).Path

if (Remove-LegacyScheduledTask) {
    Write-Host "Tâche planifiée '$TaskName' (ancien mécanisme, run.cmd en boucle) arrêtée et supprimée : elle se serait disputé le port $DhtPort avec le service."
}
Stop-DhtdnsRunning $InstallDir
$runCmd = Join-Path $InstallDir 'run.cmd'
if (Test-Path -LiteralPath $runCmd) {
    Write-Warning "run.cmd subsiste : il n'est plus exécuté par rien. Supprimez-le à la main si vous voulez : $runCmd"
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $StateDir) | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $LogDir) | Out-Null

$target = Join-Path $InstallDir 'dhtdns.com'
Copy-Item -LiteralPath $Binary -Destination $target -Force
Write-Host "Binaire installé : $target"

$wrapper = Join-Path $InstallDir "$WrapperName.exe"
Copy-Item -LiteralPath $WinswFile -Destination $wrapper -Force
Write-Host "Wrapper WinSW installé : $wrapper"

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

# WinSW lit son XML au démarrage : il suffit de le réécrire, un service déjà
# enregistré n'a pas besoin d'être réinstallé.
$xmlPath = Join-Path $InstallDir "$WrapperName.xml"
Write-Utf8NoBom $xmlPath (New-ServiceXml -InstallDir $InstallDir)
Write-Host "Configuration de service écrite : $xmlPath"

$service = Get-DhtdnsService
if (-not $service) {
    $r = Invoke-ServiceWrapper $wrapper 'install'
    if ($r.Output) { Write-Host $r.Output }
    if ($r.Code -ne 0) {
        throw "'$WrapperName.exe install' a rendu le code $($r.Code) : le service '$ServiceId' n'est pas enregistré."
    }
    Write-Host "Service '$ServiceId' enregistré."
} else {
    Write-Host "Service '$ServiceId' déjà enregistré, configuration rafraîchie."
}

$service = Get-DhtdnsService
$verb = 'start'
if ($service -and $service.Status -eq 'Running') { $verb = 'restart' }
$r = Invoke-ServiceWrapper $wrapper $verb
if ($r.Output) { Write-Host $r.Output }
if ($r.Code -ne 0) {
    throw "'$WrapperName.exe $verb' a rendu le code $($r.Code). Voir $(Join-Path $InstallDir $LogDir)\$WrapperName.wrapper.log"
}
Write-Host "Service '$ServiceId' démarré, attente du DNS local sur 127.0.0.1:53..."

Get-NetFirewallRule -DisplayName $FirewallName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName $FirewallName -Direction Inbound -Action Allow -Protocol UDP -LocalPort $DhtPort -Profile Any | Out-Null
Write-Host "Règle de pare-feu '$FirewallName' ajoutée."

Remove-NrptRule ".$Zone"
Add-DnsClientNrptRule -Namespace ".$Zone" -NameServers '127.0.0.1'
Clear-DnsClientCache
Write-Host "Règle NRPT '.$Zone' vers 127.0.0.1 ajoutée."

$ready = $false
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 1
    # La socket dual-stack apparaît en `::ffff:127.0.0.1`, pas en `127.0.0.1`.
    $ep = Get-NetUDPEndpoint -LocalPort 53 -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalAddress -match '^(127\.0\.0\.1|::ffff:127\.0\.0\.1)$' }
    if ($ep) { $ready = $true; break }
}
if (-not $ready) {
    Write-Warning "127.0.0.1:53 n'est pas encore écouté après 20 s. Voir $(Join-Path $InstallDir $LogDir)\$WrapperName.err.log."
}

$service = Get-DhtdnsService
$proc = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^dhtdns' }
$logs = Join-Path $InstallDir $LogDir
Write-Host ''
Write-Host 'Résumé :'
Write-Host "  service             : $ServiceId ($($service.Status))"
Write-Host "  processus           : $(@($proc).Count) -> $(@($proc | ForEach-Object { $_.Name }) -join ', ')"
Write-Host "  adresse Yggdrasil   : $address"
Write-Host "  hôte publié         : $Name.$Zone"
Write-Host "  journaux            : $(Join-Path $logs "$WrapperName.out.log"), $(Join-Path $logs "$WrapperName.err.log")"
Write-Host "  journaux wrapper    : $(Join-Path $logs "$WrapperName.wrapper.log")"
Write-Host "  exploitation       : Get-Service $ServiceId ; $WrapperName.exe restart|stop|status"
