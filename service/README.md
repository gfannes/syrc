# Run SYRC in the background

The supervisor starts SYRC on `127.0.0.1:1357` with stop requests enabled. Use a dedicated checkout on a branch that tracks a trusted upstream and run the service as an unprivileged user. The service account needs Git on its PATH, a compatible Zig executable, and access to the upstream without interactive prompts. Keep the supervisor scripts and state directory outside the source checkout. Start with a revision that includes this stop command.

From the host running the server, use an updated SYRC client to request an update:

```sh
syrc --mode stop --ip 127.0.0.1 --port 1357
```

The client gets an acknowledgement and returns while the update runs. If a sync or remote command is in progress, the server handles the stop request after that session finishes. The supervisor fast-forwards the checkout, builds in a staging directory, installs the resulting executable, and starts SYRC again. If Git or Zig fails, the supervisor logs the error and starts the previous executable. The work directory and blob store persist under the state directory. A server crash goes through the service manager's restart policy.

For a remote client, forward a port through SSH, for example `ssh -N -L 11357:127.0.0.1:1357 user@server`, then point the client at `127.0.0.1:11357`. Both normal client sessions and stop requests can use the tunnel. SYRC lets connected clients run commands as the service user. Limit access to the listener and any tunnel to trusted users.

## Linux with systemd

From this checkout, set up the service files and clone the upstream branch. Replace the URL if you deploy from a different upstream.

```sh
root="$HOME/.local/share/syrc"
mkdir -p "$root" "$HOME/.config/systemd/user"
git clone https://github.com/gfannes/syrc.git "$root/source"
cp service/supervise.sh "$root/supervise.sh"
cp service/syrc.service "$HOME/.config/systemd/user/syrc.service"
```

In the installed unit, replace `/absolute/path/to/zig` with the full path to Zig. If Git is installed outside the manager's PATH, add an `Environment=PATH=...` line in the service section.

```sh
systemctl --user daemon-reload
systemctl --user enable --now syrc.service
journalctl --user -u syrc.service -f
```

Enable user lingering with `loginctl enable-linger "$USER"` if the service should run after logout and start at boot. To stop the service and disable its automatic start, use `systemctl --user disable --now syrc.service`. [systemd service documentation](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html)

## macOS with launchd

From this checkout, run:

```sh
root="$HOME/Library/Application Support/SYRC"
mkdir -p "$root" "$HOME/Library/LaunchAgents"
git clone https://github.com/gfannes/syrc.git "$root/source"
cp service/supervise.sh "$root/supervise.sh"
cp service/com.syrc.server.plist "$HOME/Library/LaunchAgents/com.syrc.server.plist"
```

Replace `/ABSOLUTE/SYRC/PATH` and `/ABSOLUTE/PATH/TO/zig` in the installed plist with absolute paths. If needed, set PATH in the plist's `EnvironmentVariables` dictionary so launchd can find Git.

```sh
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.syrc.server.plist"
tail -f "$root/server.log"
```

The LaunchAgent runs while its user is logged in. Use `launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.syrc.server.plist"` to stop it for the current login. Move the installed plist out of `~/Library/LaunchAgents` if it should stay stopped across logins. [Apple launchd documentation](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html)

## Windows with Task Scheduler

From this checkout, run these commands in PowerShell as the account that will run SYRC. Git and Zig should be available on that account's PATH.

```powershell
$root = Join-Path $env:LOCALAPPDATA 'SYRC'
New-Item -ItemType Directory -Force -Path $root | Out-Null
git clone https://github.com/gfannes/syrc.git "$root\source"
Copy-Item service\supervise.ps1 "$root\supervise.ps1"

$zig = (Get-Command zig.exe -ErrorAction Stop).Source
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}\supervise.ps1" -SourceDir "{0}\source" -StateDir "{0}\state" -ZigExe "{1}"' -f $root, $zig
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arguments
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'SYRC Server' -Action $action -Trigger $trigger -Principal $principal -Settings $settings
Start-ScheduledTask -TaskName 'SYRC Server'
```

The task starts at login and logs to `$root\state\server.log`. To stop it and prevent future starts, disable it with `Disable-ScheduledTask -TaskName 'SYRC Server'`, then run `Stop-ScheduledTask -TaskName 'SYRC Server'`. [Microsoft Task Scheduler documentation](https://learn.microsoft.com/en-us/powershell/module/scheduledtasks/new-scheduledtasksettingsset)
