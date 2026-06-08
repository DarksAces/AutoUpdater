# Install-AutoUpdater.ps1 - Setup for Windows Auto-Updater
# Description: Registers the AutoUpdater.ps1 script as a Scheduled Task.

$ScriptName = "AutoUpdater.ps1"
$ScriptPath = Join-Path $PSScriptRoot $ScriptName

# Checking Administrator privileges
$IsAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

if (-not $IsAdmin) {
    Write-Error "ERROR: This script must be run as Administrator to configure the scheduled task."
    exit
}

Write-Host "Configuring Windows Auto-Updater..." -ForegroundColor Cyan

if (-not (Test-Path $ScriptPath)) {
    Write-Error "Could not find $ScriptName in the current directory."
    exit
}

$TaskName = "WindowsAutoUpdater"
$OldTaskName = "AntigravityPremiumUpdater"
$Description = "Automatic maintenance of Windows, Drivers and Applications at logon."

# Define the action (Run PowerShell with the script)
$Action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`""

# Define the trigger (At logon with a 5-minute delay to prevent boot slowdown)
$Trigger = New-ScheduledTaskTrigger -AtLogOn
$Trigger.Delay = "PT5M"

# Define the task settings
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -RunOnlyIfNetworkAvailable

# Register the task
try {
    # Unregister old task if it exists
    Unregister-ScheduledTask -TaskName $OldTaskName -Confirm:$false -ErrorAction SilentlyContinue
    
    # Unregister new task if it exists to update it
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    
    Register-ScheduledTask -TaskName $TaskName `
                           -Action $Action `
                           -Trigger $Trigger `
                           -Settings $Settings `
                           -Description $Description `
                           -RunLevel Highest `
                           -Force

    Write-Host "Success! The task '$TaskName' has been registered." -ForegroundColor Green
    Write-Host "It will run automatically 5 minutes after you log in."
    Write-Host "You can view the logs in the folder: C:\ProgramData\AutoUpdater\logs\"
} catch {
    Write-Error "Error registering the task: $_"
}

Write-Host "`nPress any key to close this window..."
Read-Host
