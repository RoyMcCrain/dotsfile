$ErrorActionPreference = 'Stop'
$label = $env:WSL_BROWSER_EDGE_LABEL
if ($label -cnotmatch '\A[a-z0-9][a-z0-9-]{0,31}\z') { throw 'Invalid profile label' }

$root = Join-Path $env:LOCALAPPDATA 'wsl-browser'
$profile = Join-Path $root "edge-$label"
function Test-ProfileArgument($commandLine, $expectedProfile) {
    if (!$commandLine) { return $false }
    $escaped = [regex]::Escape($expectedProfile)
    return $commandLine -match "(?i)(?:^|\s)--user-data-dir=(?:`"$escaped`"|$escaped)(?=\s|$)"
}

if ($args.Count -gt 0) {
    if ($args.Count -ne 1 -or $args[0] -notmatch '^[1-9][0-9]*$') { throw 'Invalid cleanup identity' }
    $identity = Get-CimInstance Win32_Process -Filter "ProcessId=$($args[0])" -ErrorAction SilentlyContinue
    if ($identity -and $identity.ExecutablePath -match '\\msedge\.exe$' -and
        (Test-ProfileArgument $identity.CommandLine $profile)) {
        $process = [Diagnostics.Process]::GetProcessById([int]$args[0])
        $process.CloseMainWindow() | Out-Null
    }
    exit
}
foreach ($path in @($root, $profile)) {
    if (Test-Path -LiteralPath $path) {
        $item = Get-Item -LiteralPath $path -Force
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Unsafe profile path' }
    }
}
if (!(Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root | Out-Null }
if (!(Test-Path -LiteralPath $profile)) { New-Item -ItemType Directory -Path $profile | Out-Null }

$profileProcesses = Get-CimInstance Win32_Process -Filter "Name='msedge.exe'"
foreach ($candidate in $profileProcesses) {
    if (Test-ProfileArgument $candidate.CommandLine $profile) { throw 'Dedicated profile is already in use' }
}

$programFiles = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) | Where-Object { $_ }
$edge = $null
foreach ($directory in $programFiles) {
    $candidate = Join-Path $directory 'Microsoft\Edge\Application\msedge.exe'
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $edge = $candidate; break }
}
if (!$edge) { throw 'Microsoft Edge was not found' }

$portFile = Join-Path $profile 'DevToolsActivePort'
$arguments = @(
    "--user-data-dir=`"$profile`"", '--remote-debugging-address=127.0.0.1',
    '--remote-debugging-port=0', '--no-first-run', '--no-default-browser-check',
    '--disable-sync', '--disable-features=msImplicitSignin,msImportOnFirstRun',
    '--new-window', 'about:blank#wsl-browser-owned'
)
$process = $null
try {
    $launchTime = [DateTime]::UtcNow
    $process = Start-Process -FilePath $edge -ArgumentList $arguments -PassThru
    for ($attempt = 0; $attempt -lt 70; $attempt++) {
        if (Test-Path -LiteralPath $portFile) {
            $file = Get-Item -LiteralPath $portFile -Force
            if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Unsafe endpoint file' }
            if ($file.LastWriteTimeUtc -ge $launchTime) { break }
        }
        Start-Sleep -Milliseconds 250
    }
    if (!(Test-Path -LiteralPath $portFile)) { throw 'Edge did not start its debugging endpoint' }
    $file = Get-Item -LiteralPath $portFile -Force
    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $file.LastWriteTimeUtc -lt $launchTime) {
        throw 'Edge endpoint file was not refreshed'
    }

    $identity = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.Id)"
    if (!$identity -or $identity.ExecutablePath -ine $edge -or
        !(Test-ProfileArgument $identity.CommandLine $profile)) {
        throw 'Edge process identity could not be verified'
    }
    $lines = @(Get-Content -LiteralPath $portFile -TotalCount 2)
    if ($lines.Count -ne 2 -or $lines[0] -notmatch '^[0-9]{1,5}$' -or
        [int]$lines[0] -lt 1 -or [int]$lines[0] -gt 65535 -or
        $lines[1] -notmatch '^/devtools/browser/[a-fA-F0-9-]+$') {
        throw 'Edge debugging endpoint was invalid'
    }
    $port = [int]$lines[0]
    $listeners = @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop)
    if (!$listeners.Count) { throw 'Edge debugging listener was not found' }
    foreach ($listener in $listeners) {
        if ($listener.OwningProcess -ne $process.Id -or $listener.LocalAddress -ne '127.0.0.1') {
            throw 'Edge debugging listener could not be verified'
        }
    }
    # Get-Content adds file metadata to strings in Windows PowerShell 5.1.
    [pscustomobject]@{ port = $port; path = [string]$lines[1]; pid = $process.Id } | ConvertTo-Json -Compress
} catch {
    if ($process) {
        $identity = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.Id)" -ErrorAction SilentlyContinue
        if ($identity -and $identity.ExecutablePath -ieq $edge -and
            (Test-ProfileArgument $identity.CommandLine $profile)) {
            $process.CloseMainWindow() | Out-Null
        }
    }
    throw 'Dedicated Edge startup verification failed'
}
