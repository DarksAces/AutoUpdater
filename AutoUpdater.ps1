# AutoUpdater.ps1 - Background Maintenance Suite
# Description: Performs Restore Point, Cleanup, Windows Updates, and Winget upgrades.

[CmdletBinding()]
param(
    [switch]$Force
)

# Check Administrator privileges
$IsAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

# Log Configuration
$LogFolder = "C:\ProgramData\AutoUpdater\logs"
$LogPath = $null
$FileLoggingEnabled = $true

try {
    if (!(Test-Path $LogFolder)) { New-Item -ItemType Directory -Path $LogFolder -Force | Out-Null }
    $CurrentDate = Get-Date -Format "yyyy-MM-dd"
    $LogPath = Join-Path $LogFolder "log_$($CurrentDate).txt"
    Add-Content -Path $LogPath -Value "" -ErrorAction Stop
} catch {
    $FileLoggingEnabled = $false
    Write-Warning "Cannot write to primary log directory ($LogFolder). Trying user TEMP directory fallback..."
    try {
        $LogFolder = Join-Path $env:TEMP "AutoUpdater\logs"
        if (!(Test-Path $LogFolder)) { New-Item -ItemType Directory -Path $LogFolder -Force | Out-Null }
        $CurrentDate = Get-Date -Format "yyyy-MM-dd"
        $LogPath = Join-Path $LogFolder "log_$($CurrentDate).txt"
        Add-Content -Path $LogPath -Value "" -ErrorAction Stop
        $FileLoggingEnabled = $true
    } catch {
        $FileLoggingEnabled = $false
        Write-Warning "File logging is completely disabled. Running in console-only mode."
    }
}

function Write-Log {
    param([string]$Message)
    $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $FullMessage = "[$Timestamp] $Message"
    Write-Host $FullMessage
    if ($FileLoggingEnabled -and $LogPath) {
        try {
            Add-Content -Path $LogPath -Value $FullMessage -ErrorAction SilentlyContinue
        } catch {
            # Ignore logging write errors
        }
    }
}

if (-not $IsAdmin) {
    Write-Warning "This script is not running as Administrator. Tasks requiring elevated privileges (Windows Update, DISM, Restore Point) will fail."
}

function Manage-Logs {
    Write-Log "Managing log history (cleaning entries older than 7 days)..."
    try {
        $LimitDate = (Get-Date).AddDays(-7)
        $OldLogs = Get-ChildItem -Path $LogFolder -Filter "log_*.txt" | Where-Object { $_.LastWriteTime -lt $LimitDate }
        
        foreach ($File in $OldLogs) {
            Write-Log "Deleting old log file: $($File.Name)"
            Remove-Item -Path $File.FullName -Force
        }
    } catch {
        Write-Log "Error managing logs: $_"
    }
}

function Show-Notification {
    param([string]$Title, [string]$Message)
    try {
        [reflection.assembly]::LoadWithPartialName('System.Windows.Forms') | Out-Null
        [reflection.assembly]::LoadWithPartialName('System.Drawing') | Out-Null
        $notification = New-Object System.Windows.Forms.NotifyIcon
        $notification.Icon = [System.Drawing.SystemIcons]::Information
        $notification.Visible = $true
        $notification.ShowBalloonTip(5000, $Title, $Message, [System.Windows.Forms.ToolTipIcon]::Info)
        Start-Sleep -Seconds 2
        $notification.Dispose()
    } catch {
        Write-Log "Error showing notification: $_"
    }
}

function Create-RestorePoint {
    Write-Log "Creating system restore point..."
    try {
        Checkpoint-Computer -Description "AutoUpdater_Backup" -RestorePointType "APPLICATION_INSTALL" -ErrorAction SilentlyContinue
        Write-Log "Restore point requested."
    } catch {
        Write-Log "Could not create restore point: $_"
    }
}

function Check-DiskHealth {
    Write-Log "Checking physical disk health..."
    try {
        $Disks = Get-PhysicalDisk | Select-Object FriendlyName, HealthStatus, OperationalStatus
        foreach ($Disk in $Disks) {
            $Status = "$($Disk.FriendlyName): $($Disk.HealthStatus) ($($Disk.OperationalStatus))"
            Write-Log "Disk Health - $Status"
            if ($Disk.HealthStatus -ne "Healthy") {
                Show-Notification "Disk Warning" "Disk $($Disk.FriendlyName) is reporting: $($Disk.HealthStatus)"
            }
        }
    } catch {
        Write-Log "Error checking disk health: $_"
    }
}

function Run-Cleanup {
    Write-Log "Starting temporary file cleanup..."
    try {
        # Flush DNS cache
        Write-Log "Flushing DNS client cache..."
        Clear-DnsClientCache -ErrorAction SilentlyContinue

        # Clean User Temp (excluding our own AutoUpdater directory to prevent deleting logs/state)
        Write-Log "Cleaning User Temp folder..."
        $UserTemp = $env:TEMP
        if (Test-Path $UserTemp) {
            Get-ChildItem -Path $UserTemp -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "AutoUpdater" } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        
        # Clean Windows Temp
        Write-Log "Cleaning Windows Temp folder..."
        $WinTemp = "C:\Windows\Temp"
        if (Test-Path $WinTemp) {
            Get-ChildItem -Path $WinTemp -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        
        # Empty Recycle Bin
        Write-Log "Emptying Recycle Bin..."
        Clear-RecycleBin -Force -ErrorAction SilentlyContinue

        # Clean DirectX Shader Cache
        Write-Log "Cleaning DirectX Shader Cache..."
        $ShaderPaths = @(
            "$env:LOCALAPPDATA\Microsoft\DirectX\ShaderCache",
            "$env:LOCALAPPDATA\NVIDIA\DXCache",
            "$env:LOCALAPPDATA\AMD\DxCache"
        )
        foreach ($Path in $ShaderPaths) {
            if (Test-Path $Path) {
                Get-ChildItem -Path $Path -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        
        # DISM Component Store cleanup (frees up outdated update files)
        Write-Log "Starting DISM Component Store cleanup..."
        try {
            $DismProcess = Start-Process "dism.exe" -ArgumentList "/online /cleanup-image /startcomponentcleanup" -NoNewWindow -PassThru -Wait
            Write-Log "DISM Component Store cleanup finished with exit code: $($DismProcess.ExitCode)"
        } catch {
            Write-Log "Error running DISM cleanup: $_"
        }

        Write-Log "Cleanup completed."
    } catch {
        Write-Log "Error during cleanup: $_"
    }
}

function Update-Apps {
    Write-Log "Checking for application updates (Winget)..."
    try {
        $Output = winget upgrade --all --silent --accept-package-agreements --accept-source-agreements
        Write-Log "Winget output: $Output"
    } catch {
        Write-Log "Error during Winget upgrade: $_"
    }
}

function Sync-Store {
    Write-Log "Triggering Microsoft Store background synchronization..."
    try {
        Start-Process "wsreset.exe" -ArgumentList "-i" -WindowStyle Hidden
        Write-Log "Store sync triggered."
    } catch {
        Write-Log "Error triggering Store sync: $_"
    }
}

function Update-Office {
    $C2RPath = "C:\Program Files\Common Files\microsoft shared\ClickToRun\OfficeC2RClient.exe"
    if (Test-Path $C2RPath) {
        Write-Log "Checking for Microsoft Office updates..."
        try {
            Start-Process $C2RPath -ArgumentList "/update user displaylevel=false forceappshutdown=false" -Wait
            Write-Log "Office update check finished."
        } catch {
            Write-Log "Error updating Office: $_"
        }
    }
}

function Update-WSL {
    if (Get-Command "wsl" -ErrorAction SilentlyContinue) {
        Write-Log "Checking for WSL updates..."
        try {
            $Output = wsl --update
            Write-Log "WSL Output: $Output"
        } catch {
            Write-Log "Error updating WSL: $_"
        }
    }
}

function Update-Windows {
    Write-Log "Checking for Windows Updates..."
    try {
        $Session = New-Object -ComObject Microsoft.Update.Session
        $Searcher = $Session.CreateUpdateSearcher()
        
        Write-Log "Scanning Microsoft catalog..."
        $SearchResult = $Searcher.Search("IsInstalled=0 and Type='Software'")
        
        if ($SearchResult.Updates.Count -eq 0) {
            Write-Log "No Windows Updates pending."
            return $false
        }

        $UpdatesToInstall = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($Update in $SearchResult.Updates) {
            if ($Update.Title -like "*Preview*" -and $Update.Title -notlike "*Driver*") {
                Write-Log "Skipping Preview update: $($Update.Title)"
                continue
            }
            Write-Log "Adding to download: $($Update.Title)"
            $UpdatesToInstall.Add($Update)
        }

        if ($UpdatesToInstall.Count -eq 0) {
            Write-Log "No filtered updates to install."
            return $false
        }

        Write-Log "Downloading $($UpdatesToInstall.Count) updates..."
        $Downloader = $Session.CreateUpdateDownloader()
        $Downloader.Updates = $UpdatesToInstall
        $Downloader.Download()

        Write-Log "Installing updates..."
        $Installer = $Session.CreateUpdateInstaller()
        $Installer.Updates = $UpdatesToInstall
        $InstallResult = $Installer.Install()
        
        Write-Log "Installation result code: $($InstallResult.ResultCode)"
        return $InstallResult.RebootRequired
    } catch {
        Write-Log "Error during Windows Update: $_"
        return $false
    }
}

function Test-OnBattery {
    try {
        $Battery = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue
        if (-not $Battery) { return $false }
        foreach ($B in $Battery) {
            if ($B.BatteryStatus -eq 1) {
                return $true
            }
        }
        return $false
    } catch {
        return $false
    }
}

$LastRunFile = Join-Path $LogFolder "last_run.txt"

function Test-ShouldRunHeavyTasks {
    if ($Force) {
        Write-Log "Force flag active. Proceeding with all maintenance tasks."
        return $true
    }
    
    if (Test-Path $LastRunFile) {
        try {
            $LastRunContent = Get-Content -Path $LastRunFile -Raw -ErrorAction SilentlyContinue
            if ([DateTime]::TryParse($LastRunContent, [ref](Get-Date))) {
                $LastRunDate = [DateTime]$LastRunContent
                $HoursSinceLastRun = ((Get-Date) - $LastRunDate).TotalHours
                if ($HoursSinceLastRun -lt 24) {
                    Write-Log "Maintenance tasks already ran $($HoursSinceLastRun | ForEach-Object { [Math]::Round($_, 1) }) hours ago. Skipping heavy updates to optimize performance."
                    return $false
                }
            }
        } catch {
            Write-Log "Error reading last run timestamp: $_"
        }
    }
    return $true
}

function Save-LastRunTimestamp {
    try {
        (Get-Date).ToString("o") | Out-File -FilePath $LastRunFile -Encoding utf8 -Force
        Write-Log "Successfully saved run timestamp."
    } catch {
        Write-Log "Failed to write last run timestamp: $_"
    }
}

function Update-ScoopAndChoco {
    if (Get-Command "scoop" -ErrorAction SilentlyContinue) {
        Write-Log "Checking for Scoop updates..."
        try {
            $Output = scoop update * 2>&1
            Write-Log "Scoop output: $Output"
        } catch {
            Write-Log "Error updating Scoop packages: $_"
        }
    }
    
    if (Get-Command "choco" -ErrorAction SilentlyContinue) {
        Write-Log "Checking for Chocolatey updates..."
        try {
            $Output = choco upgrade all -y 2>&1
            Write-Log "Chocolatey output: $Output"
        } catch {
            Write-Log "Error updating Chocolatey packages: $_"
        }
    }
}

# --- MAIN EXECUTION ---
$RebootNeeded = $false
Show-Notification "Auto Updater" "Starting system maintenance..."
Write-Log "--- MAINTENANCE START ---"

# 1. Log Management (Cleanup old logs)
Manage-Logs

# 2. Disk Health Check
Check-DiskHealth

# 3. Cleanup (including Recycle Bin, DirectX Cache, Component Store, and DNS)
Run-Cleanup

# Check if we should perform resource-intensive tasks
$OnBattery = Test-OnBattery
$ShouldRunHeavy = Test-ShouldRunHeavyTasks

if ($OnBattery -and -not $Force) {
    Write-Log "System is running on battery. Heavy updates skipped to conserve power."
    Show-Notification "Auto Updater" "Skipping heavy updates (running on battery power)."
    $ShouldRunHeavy = $false
}

if ($ShouldRunHeavy) {
    # 4. Create Restore Point
    Create-RestorePoint

    # 5. Support Scoop & Chocolatey updates
    Update-ScoopAndChoco

    # 6. Applications (Winget)
    Update-Apps

    # 7. Microsoft Store Sync
    Sync-Store

    # 8. Microsoft Office
    Update-Office

    # 9. WSL Updates
    Update-WSL

    # 10. Windows Updates
    $RebootNeeded = Update-Windows
    
    # Save the timestamp of this successful heavy run
    Save-LastRunTimestamp
} else {
    Write-Log "Heavy updates skipped (already run recently or battery safety triggered)."
}

Write-Log "--- MAINTENANCE FINISHED ---"

if ($RebootNeeded) {
    Show-Notification "Maintenance Completed" "Updates were installed. A reboot is required to finish."
} else {
    Show-Notification "Maintenance Completed" "Your PC is optimized."
}
