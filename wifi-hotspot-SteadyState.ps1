# ================================
# GLOBAL SETTINGS
# ================================
$Global:LogFile = "$PSScriptRoot\hotspot_log.txt"
$Global:MaxRetries = 5
$Global:RetryDelaySeconds = 2

# ================================
# LOGGING FUNCTION (console + file)
# ================================
function Log {
    param(
        [string]$Level = "INFO",
        [string]$Message
    )

    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
    $line = "[$ts] [$Level] $Message"

    Write-Host $line
    Add-Content -Path $Global:LogFile -Value $line
}

# ================================
# PAUSE FUNCTION (prevents window closing)
# ================================
function Pause-OnError {
    param(
        [string]$Message = "Script failed. Press any key to continue..."
    )

    Write-Host "`n[PAUSE] $Message" -ForegroundColor Yellow
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

# ================================
# RETRY HELPER (critical for your issue)
# ================================
function Invoke-WithRetry {
    param(
        [scriptblock]$ScriptBlock,
        [string]$ActionName = "Operation"
    )

    for ($i = 1; $i -le $Global:MaxRetries; $i++) {
        try {
            Log "STEP" "$ActionName (Attempt $i)"
            return & $ScriptBlock
        }
        catch {
            Log "WARN" "$ActionName failed on attempt $i"
            Log "WARN" $_.Exception.Message

            if ($i -eq $Global:MaxRetries) {
                Log "FAIL" "$ActionName failed after $Global:MaxRetries attempts"
                throw
            }

            Start-Sleep -Seconds ($Global:RetryDelaySeconds * $i)
        }
    }
}

param(
    [int]$CheckInterval = 15,
    [string]$PingTarget = "8.8.8.8",
    [int]$MaxConsecutiveFailures = 5,
    [int]$MaxPingFailures = 10
)

# ------------------------------------------------
# LOGGING
# ------------------------------------------------

function Log {
    param($msg)
    Write-Host "[INFO]  $msg" -ForegroundColor Cyan
}

function LogStep {
    param($msg)
    Write-Host "[STEP]  $msg" -ForegroundColor White
}

function LogOK {
    param($msg)
    Write-Host "[ OK ]  $msg" -ForegroundColor Green
}

function LogWarn {
    param($msg)
    Write-Host "[WARN]  $msg" -ForegroundColor Yellow
}

function LogErr {
    param($msg)
    Write-Host "[FAIL]  $msg" -ForegroundColor Red
}

function Fatal {
    param($msg)

    LogErr $msg
    LogErr "Script terminating."

    exit 1
}

# ------------------------------------------------
# ENVIRONMENT
# ------------------------------------------------

cls

LogStep "Current working directory"

pwd

LogStep "PowerShell version"

$PSVersionTable | Format-List

# ------------------------------------------------
# Services
# ------------------------------------------------
$serviceName = "WlanSvc"   # example: Wi-Fi service

$svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue

if ($svc -and $svc.Status -ne 'Running') {
    Start-Service -Name $serviceName
}
Start-Service SharedAccess

# ------------------------------------------------
# LOAD ASSEMBLIES
# ------------------------------------------------

# ------------------------------------------------
# LOAD ASSEMBLIES (FIXED)
# ------------------------------------------------
Add-Type -AssemblyName System.Runtime.WindowsRuntime

function LoadAssembly {
    param($Name)

    try {
        LogStep "Loading assembly: $Name"

        $asm = [System.Reflection.Assembly]::LoadWithPartialName($Name)

        if (-not $asm) {
            throw "Assembly not found"
        }

        LogOK "Loaded: $($asm.FullName)"

        if ($asm.Location) {
            Log "Assembly path: $($asm.Location)"
        }

        return $asm
    }
    catch {
        LogErr "Assembly load failed: $Name"
        $_ | Format-List * -Force
        Fatal "Cannot continue without assembly"
    }
}


# Core .NET (usually already loaded, but safe)
LoadAssembly "System"
LoadAssembly "System.Core"

# Networking (this is what you actually need)
LoadAssembly "System.Net.NetworkInformation"


###################################################################################################################
if (1) {
    # If using Add-Type, the assembly is loaded into the current AppDomain, 
    # so you first need to retrieve the assembly object from the domain.
    $loadedAssembly = [AppDomain]::CurrentDomain.GetAssemblies()

    # List the public classes in the assembly
    $classes = $loadedAssembly.GetTypes() | Where-Object { $_.IsClass -and $_.IsPublic }

    # Display the class names
    $classes.FullName
}


###################################################################################################################
if (0) {
# ------------------------------------------------
# LOAD WINRT METADATA
# ------------------------------------------------

    $winmd = "$env:WINDIR\System32\WinMetadata\Windows.System.winmd"
    #"C:\Windows\System32\WinMetadata\Windows.System.winmd"

    LogStep "Checking WinRT metadata"

    if (!(Test-Path $winmd)) {

        Fatal "Windows.System.winmd not found at $winmd"
    }

    Log "Metadata path: $winmd"

    try {

        $WinRTAssembly = [System.Reflection.Assembly]::LoadFile($winmd)

        LogOK "WinRT metadata loaded"

        Log "Loaded assembly path: $($WinRTAssembly.Location)"

    }
    catch {

        LogErr "WinRT metadata load failure"

        $_ | Format-List * -Force

        Fatal "Cannot continue"
    }

}

# ------------------------------------------------
# PRINT METHODS
# ------------------------------------------------

LogStep "Listing methods for NetworkInformation"

try {

    $methods = [System.Net.NetworkInformation].GetMethods()

    foreach ($m in $methods) {

        Write-Host "Method: $($m.Name)" -ForegroundColor Gray

    }

}
catch {

    LogErr "Method enumeration failed"

    $_ | Format-List * -Force
}


# ------------------------------------------------
# GET CONNECTION PROFILE
# ------------------------------------------------
LogStep "Getting Internet Connection Profile"

try {
 
    $rawProfile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()

    if ($null -eq $rawProfile) {
        throw "No InternetConnectionProfile returned"
    }

    # Force correct WinRT type
    $profile = [Windows.Networking.Connectivity.ConnectionProfile]$rawProfile

    LogOK "Profile type:" $profile.GetType().FullName

    LogStep "Checking tethering capability"

    $capability = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::GetTetheringCapabilityFromConnectionProfile($profile)

    LogOK "Capability:" $capability
}
catch {
    LogErr "Capability check failed"
    $_ | Format-List -Force
}

# ------------------------------------------------
# CREATE TETHER MANAGER
# ------------------------------------------------

LogStep "Creating tethering manager"

try {

    $manager = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($profile)

    LogOK "Tethering manager created"

}
catch {

    LogErr "Tethering manager creation failed"

    $_ | Format-List * -Force

    Fatal "Cannot control hotspot"
}

# ------------------------------------------------
# INTERNET TEST
# ------------------------------------------------

function TestInternet {

    LogStep "Ping test @’ $PingTarget"

    try {

        $ok = Test-Connection $PingTarget -Count 1 -Quiet

        if ($ok) {

            LogOK "Ping success"
            return $true

        } else {

            LogWarn "Ping failed"
            return $false

        }

    }
    catch {

        LogErr "Ping exception"

        $_ | Format-List * -Force

        return $false
    }
}

# ------------------------------------------------
# HOTSPOT POWER CYCLE
# ------------------------------------------------

function PowerCycleHotspot {

    LogStep "Stopping hotspot"

    try {

        $manager.StopTetheringAsync()

        LogOK "Stop command issued"

    }
    catch {

        LogErr "Stop hotspot failed"

        $_ | Format-List * -Force
    }

    Start-Sleep 5

    LogStep "Starting hotspot"

    try {

        $manager.StartTetheringAsync()

        LogOK "Start command issued"

    }
    catch {

        LogErr "Start hotspot failed"

        $_ | Format-List * -Force
    }
}

# ------------------------------------------------
# STARTUP
# ------------------------------------------------

LogStep "Startup hotspot power cycle"

PowerCycleHotspot

# ------------------------------------------------
# MONITOR LOOP
# ------------------------------------------------

# --- STATE TRACKING ---
$consecutiveFailures = 0
$totalPingFailures   = 0

while ($true) {

    LogStep "Connectivity check"

    if (!(TestInternet)) {

        LogWarn "Internet failure detected"
        $consecutiveFailures++
        $totalPingFailures++
    }
    else {

         # Reset ONLY consecutive failures
         $consecutiveFailures = 0
    }

    # --- THRESHOLD CHECK ---
    $shouldReset =
        ($consecutiveFailures -ge $MaxConsecutiveFailures) -or
        ($totalPingFailures   -ge $MaxPingFailures)

    if ($shouldReset) {
        # --- RESET COUNTERS ---
        $consecutiveFailures = 0
        $totalPingFailures   = 0

        PowerCycleHotspot
    }

    Start-Sleep $CheckInterval
}