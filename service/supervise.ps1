param(
    [Parameter(Mandatory = $true)][string]$SourceDir,
    [Parameter(Mandatory = $true)][string]$StateDir,
    [Parameter(Mandatory = $true)][string]$ZigExe,
    [ValidateRange(1, 65535)][int]$Port = 1357,
    [string]$BindAddress = '127.0.0.1',
    [string]$GitExe = 'git'
)

$ErrorActionPreference = 'Stop'
$env:GIT_TERMINAL_PROMPT = '0'
$env:ZIG_GLOBAL_CACHE_DIR = Join-Path $StateDir 'zig-cache'
$bin = Join-Path $StateDir 'bin'
$work = Join-Path $StateDir 'work'
$store = Join-Path $StateDir 'store'
$stage = Join-Path $StateDir 'build'
$server = Join-Path $bin 'syrc.exe'
$log = Join-Path $StateDir 'server.log'

New-Item -ItemType Directory -Force -Path $bin, $work, $store | Out-Null
Start-Transcript -Path $log -Append | Out-Null

function Build-Server {
    Push-Location -LiteralPath $SourceDir
    try {
        & $ZigExe build --prefix $stage -Doptimize=ReleaseSafe
        if ($LASTEXITCODE -ne 0) { throw "Zig exited with status $LASTEXITCODE." }

        $candidate = Join-Path $stage 'bin\syrc.exe'
        if ([IO.File]::Exists($server)) {
            [IO.File]::Replace($candidate, $server, [NullString]::Value)
        } else {
            [IO.File]::Move($candidate, $server)
        }
    } finally {
        Pop-Location
    }
}

function Update-Source {
    $changes = & $GitExe -C $SourceDir status --porcelain --untracked-files=no
    if ($LASTEXITCODE -ne 0) { throw "Git status exited with status $LASTEXITCODE." }
    if ($changes) { throw 'The source checkout has tracked changes.' }

    & $GitExe -C $SourceDir pull --ff-only --no-rebase
    if ($LASTEXITCODE -ne 0) { throw "Git pull exited with status $LASTEXITCODE." }
}

try {
    if (-not (Test-Path -LiteralPath $server -PathType Leaf)) { Build-Server }

    Set-Location -LiteralPath $work
    while ($true) {
        & $server --mode server --allow-stop --ip $BindAddress --port $Port --base $work --store $store
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

        Write-Host 'SYRC accepted a stop request. Updating and rebuilding.'
        try {
            Update-Source
            Build-Server
            Write-Host 'SYRC build installed.'
        } catch {
            Write-Warning "SYRC update failed. Restarting the previous executable. $_"
        }
    }
} finally {
    Stop-Transcript | Out-Null
}
