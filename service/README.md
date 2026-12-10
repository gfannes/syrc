# Run SYRC in the background

From a SYRC Git checkout on a branch with a configured upstream, run:

```sh
rake service:install
```

Run it as the user who should run SYRC. Ruby, Rake, Git and a compatible Zig
must be available on PATH. The installer uses the current commit and tracks
the checkout's configured upstream for future updates. Git must be able to
fetch from that upstream without prompting when the service is running.

The task resolves the executable paths, builds SYRC and registers and starts
the user job. Run the same command to reinstall. It fast-forwards an existing
service checkout to your current commit when possible, keeps a service checkout
that is already ahead, and reports tracked changes or diverging histories.
It builds the replacement before stopping the existing job and preserves the
work directory, blob store and logs.

The supervisor starts SYRC on `127.0.0.1:1357` with stop requests enabled.

From the host running the server, use an updated SYRC client to request an update:

```sh
syrc --mode stop --ip 127.0.0.1 --port 1357
```

The client gets an acknowledgement and returns while the update runs. If a sync or remote command is in progress, the server handles the stop request after that session finishes. The supervisor fast-forwards the checkout, builds in a staging directory, installs the resulting executable, and starts SYRC again. If Git or Zig fails, the supervisor logs the error and starts the previous executable. The work directory and blob store persist under the state directory. A server crash goes through the service manager's restart policy.

For a remote client, forward a port through SSH, for example `ssh -N -L 11357:127.0.0.1:1357 user@server`, then point the client at `127.0.0.1:11357`. Both normal client sessions and stop requests can use the tunnel. SYRC lets connected clients run commands as the service user. Limit access to the listener and any tunnel to trusted users.

## Linux with systemd

The service lives under `~/.local/share/syrc`. Follow its log with
`journalctl --user -u syrc.service -f`. To stop it and disable automatic start,
run `systemctl --user disable --now syrc.service`.

Use `loginctl enable-linger "$USER"` if the service should run after logout and
start at boot. [systemd service documentation](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html)

## macOS with launchd

The LaunchAgent runs while its user is logged in. Its log is at
`~/Library/Application Support/SYRC/server.log`. To stop it, run:

```sh
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.syrc.server.plist"
```

Move the installed plist out of `~/Library/LaunchAgents` if it should stay
stopped across logins. [Apple launchd documentation](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html)

## Windows with Task Scheduler

The `SYRC Server` task starts at login. Its log is at
`%LOCALAPPDATA%\SYRC\state\server.log`. To stop it and disable automatic start,
run these commands in PowerShell:

```powershell
Disable-ScheduledTask -TaskName 'SYRC Server'
Stop-ScheduledTask -TaskName 'SYRC Server'
```

See the [Microsoft Task Scheduler documentation](https://learn.microsoft.com/en-us/powershell/module/scheduledtasks/register-scheduledtask).
