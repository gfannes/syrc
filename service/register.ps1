param(
    [Parameter(Mandatory = $true)][ValidateSet('Stop', 'Start')][string]$Operation,
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)][string]$ZigExe,
    [Parameter(Mandatory = $true)][string]$GitExe
)

$ErrorActionPreference = 'Stop'
$name = 'SYRC Server'

if ($Operation -eq 'Stop') {
    $task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if ($task -and $task.State -in 'Running', 'Queued') {
        Stop-ScheduledTask -InputObject $task
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-ScheduledTask -TaskName $name -TaskPath '\').State -in 'Running', 'Queued') {
            if ((Get-Date) -ge $deadline) { throw 'Timed out waiting for the previous SYRC task to stop.' }
            Start-Sleep -Milliseconds 250
        }
    }
    exit 0
}

$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}\supervise.ps1" -SourceDir "{0}\source" -StateDir "{0}\state" -ZigExe "{1}" -GitExe "{2}"' -f $Root, $ZigExe, $GitExe
$action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument $arguments
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $name -TaskPath '\'
