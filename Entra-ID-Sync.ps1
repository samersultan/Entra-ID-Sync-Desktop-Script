<#
.SYNOPSIS
    Triggers Microsoft Entra ID Connect (Azure AD Connect) sync cycles.

.DESCRIPTION
    - Self-elevates to run as Administrator (UAC prompt).
    - Defaults to Delta sync: Start-ADSyncSyncCycle -PolicyType Delta
    - Supports Full sync via -Full (PolicyType Initial).
    - Shows scheduler status via -StatusOnly.
    - Waits if a sync is already in progress.
    - Logs output to %ProgramData%\EntraConnect\Sync_YYYYMMDD_HHMMSS.log
    - Keeps the window open at the end (unless -NoPause is used).

.PARAMETER Full
    Forces a full (Initial) sync instead of a delta sync.

.PARAMETER StatusOnly
    Only displays ADSync scheduler status; no sync started.

.PARAMETER NoPause
    Do not prompt to keep the PowerShell window open after completion.

.EXAMPLE
    .\Run-EntraSync.ps1
    # Delta sync (default)

.EXAMPLE
    .\Run-EntraSync.ps1 -Full
    # Full sync

.EXAMPLE
    .\Run-EntraSync.ps1 -StatusOnly
    # Only shows status

.EXAMPLE
    .\Run-EntraSync.ps1 -NoPause
    # Run without the final "Press Enter to close" prompt
#>

[CmdletBinding()]
param(
    [switch]$Full,
    [switch]$StatusOnly,
    [switch]$NoPause
)

# --- Self-elevate to Admin if needed (forward switches) ---
function Ensure-Admin {
    $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host "Re-launching with elevated privileges..." -ForegroundColor Yellow
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'

        # Forward any switches the user set (-Full, -StatusOnly, -NoPause)
        $forward = @()
        if ($PSBoundParameters.ContainsKey('Full'))       { $forward += '-Full' }
        if ($PSBoundParameters.ContainsKey('StatusOnly')) { $forward += '-StatusOnly' }
        if ($PSBoundParameters.ContainsKey('NoPause'))    { $forward += '-NoPause' }

        $psi.Arguments = @(
            '-NoProfile',
            '-ExecutionPolicy','Bypass',
            '-File', ('"' + $PSCommandPath + '"')
        ) + $forward -join ' '
        $psi.Verb = 'runas'
        try {
            [Diagnostics.Process]::Start($psi) | Out-Null
        } catch {
            Write-Error "Elevation was denied (UAC prompt canceled). Exiting."
        }
        exit
    }
}
Ensure-Admin

$ErrorActionPreference = 'Stop'

# --- Start transcript logging ---
try {
    $logDir = Join-Path $env:ProgramData 'EntraConnect'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $global:TranscriptPath = Join-Path $logDir "Sync_$stamp.log"
    Start-Transcript -Path $global:TranscriptPath -ErrorAction SilentlyContinue | Out-Null
} catch {
    Write-Warning "Could not start transcript logging: $($_.Exception.Message)"
}

Write-Host "Microsoft Entra Connect Sync Helper" -ForegroundColor Cyan
Write-Host "Started: $(Get-Date)" -ForegroundColor DarkGray

# --- Verify ADSync module / commands ---
function Ensure-ADSyncModule {
    if (-not (Get-Module -Name ADSync)) {
        if (-not (Get-Module -ListAvailable -Name ADSync)) {
            throw "ADSync PowerShell module not found.
Ensure this is the Entra ID Connect (Azure AD Connect) server and that the sync module is installed."
        }
        Import-Module ADSync -ErrorAction Stop
    }
    foreach ($cmd in 'Get-ADSyncScheduler','Start-ADSyncSyncCycle') {
        if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) {
            throw "Required command '$cmd' is not available from ADSync module."
        }
    }
}

# --- Helper: Wait until in-progress sync finishes ---
function Wait-ForSyncToComplete {
    param(
        [int]$TimeoutSeconds = 900,   # 15 minutes
        [int]$PollSeconds = 3
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-ADSyncScheduler).SyncCycleInProgress) {
        if ((Get-Date) -ge $deadline) {
            throw "Timed out waiting for the existing sync cycle to complete."
        }
        Write-Host "A sync cycle is in progress...waiting $PollSeconds sec." -ForegroundColor Yellow
        Start-Sleep -Seconds $PollSeconds
    }
}

try {
    Ensure-ADSyncModule

    $sched = Get-ADSyncScheduler
    Write-Host ""
    Write-Host "Current Scheduler Status:" -ForegroundColor Cyan
    $sched | Select-Object `
        SyncCycleInProgress, `
        NextSyncCyclePolicyType, `
        NextSyncCycleStartTime, `
        PurgeRunHistoryInterval, `
        SyncCycleEnabled | Format-List

    if ($StatusOnly) {
        Write-Host "`nStatusOnly specified: no sync will be started." -ForegroundColor Yellow
        return
    }

    # Wait if a cycle is already in progress
    if ($sched.SyncCycleInProgress) { Wait-ForSyncToComplete }

    $policy = if ($Full) { 'Initial' } else { 'Delta' }
    Write-Host ""
    Write-Host "Starting $policy sync..." -ForegroundColor Green

    $result = Start-ADSyncSyncCycle -PolicyType $policy

    Write-Host "Sync triggered. Result:" -ForegroundColor Green
    $result | Format-List

    # Show updated status
    Start-Sleep -Seconds 2
    $sched2 = Get-ADSyncScheduler
    Write-Host ""
    Write-Host "Updated Scheduler Status:" -ForegroundColor Cyan
    $sched2 | Select-Object `
        SyncCycleInProgress, `
        NextSyncCyclePolicyType, `
        NextSyncCycleStartTime | Format-List

    Write-Host ""
    Write-Host "Done. $(Get-Date)" -ForegroundColor DarkGray
    if ($global:TranscriptPath) {
        Write-Host "Log: $global:TranscriptPath" -ForegroundColor DarkGray
    }
}
catch {
    Write-Error $_
}
finally {
    try { Stop-Transcript | Out-Null } catch {}
    if (-not $NoPause) {
        Write-Host ""
        Write-Host "Press Enter to close this window..." -ForegroundColor Yellow
        Read-Host | Out-Null
    }
}
