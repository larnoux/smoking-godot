[CmdletBinding()]
param(
    [string]$GodotPath = '',
    [string]$Template = '',
    [string]$ReferenceZip = $env:SG_REFERENCE_ZIP,
    [string]$RustSdk = $env:SG_RUST_SDK,
    [Parameter(Mandatory = $true)][string]$OutDir,
    ## Scratch for the worker pack, the logs and the identity report. Empty means a new
    ## folder under %TEMP% that this script removes at the end. A folder you name is yours:
    ## it is created if absent and nothing in it is removed.
    [string]$WorkDir = '',
    ## The checkout whose files the package and the kit are built from. Empty means the one
    ## this script lies in.
    [string]$RepoRoot = ''
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$RepoRoot = [IO.Path]::GetFullPath($RepoRoot)
. (Join-Path $PSScriptRoot 'progress.ps1')

$script:failure = $null
$script:timings = [ordered]@{}

function Stop-Step {
    param([string]$Step, [string]$Reason, [string[]]$Detail = @())
    $script:failure = [pscustomobject]@{ step = $Step; reason = $Reason; detail = @($Detail) }
    throw 'importer-package-step-failed'
}

## One argument the way CommandLineToArgvW will read it back. Start-Process joins its
## ArgumentList with spaces and quotes nothing, and several of these are paths.
function ConvertTo-QuotedArgument {
    param([string]$Text)
    if ($Text.Length -gt 0 -and $Text -notmatch '[\s"]') { return $Text }
    $escaped = [regex]::Replace($Text, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return '"' + $escaped + '"'
}

## Run a program with both streams to files and hand back its exit code. Not `& exe 2>&1`:
## under 'Stop' the first stderr line of a native program ends a PowerShell 5.1 script.
## `EnvChanges` sets (or, with $null, removes) variables for this child only; `CleanEnvironment` is
## prove_full_import.py's clean_environment: no PYTHON*, SMOKING_* or SG_* variable, and a
## PATH of the Windows directories alone. Both are put back as soon as the child has started.
function Invoke-Child {
    param(
        [string]$Exe,
        [string[]]$ChildArgs,
        [string]$Label,
        [double]$TimeoutSeconds,
        [hashtable]$EnvChanges = @{},
        [switch]$CleanEnvironment
    )
    $stdoutFile = Join-Path $script:logDir "$Label.out.txt"
    $stderrFile = Join-Path $script:logDir "$Label.err.txt"
    $changes = @{}
    foreach ($key in $EnvChanges.Keys) { $changes[[string]$key] = $EnvChanges[$key] }
    if ($CleanEnvironment) {
        foreach ($name in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
            if ([string]$name -match '^(PYTHON|SMOKING_|SG_)') { $changes[[string]$name] = $null }
        }
        $changes['PATH'] = 'C:\Windows\System32;C:\Windows'
    }
    $saved = @{}
    foreach ($name in $changes.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    $quoted = @($ChildArgs | ForEach-Object { ConvertTo-QuotedArgument ([string]$_) })
    $began = Get-Date
    try {
        foreach ($name in $changes.Keys) { [Environment]::SetEnvironmentVariable($name, $changes[$name], 'Process') }
        $process = Start-Process -FilePath $Exe -ArgumentList $quoted -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
        ## Read .Handle before .ExitCode or the exit code comes back empty.
        $null = $process.Handle
    } finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
    Wait-While -Running { (-not $process.HasExited) -and (((Get-Date) - $began).TotalSeconds -lt $TimeoutSeconds) }
    $timedOut = -not $process.HasExited
    if ($timedOut) {
        $null = & taskkill.exe /PID $process.Id /T /F 2>$null
        $process.WaitForExit()
    } else {
        $process.WaitForExit()
    }
    $text = ''
    $errText = ''
    if (Test-Path -LiteralPath $stdoutFile) { $text = [IO.File]::ReadAllText($stdoutFile) }
    if (Test-Path -LiteralPath $stderrFile) { $errText = [IO.File]::ReadAllText($stderrFile) }
    return [pscustomobject]@{
        Code     = $process.ExitCode
        TimedOut = $timedOut
        Seconds  = ((Get-Date) - $began).TotalSeconds
        Stdout   = $text
        Stderr   = $errText
    }
}

## The tool's own reason code if its last stderr line starts with one (`maps_kit_engine_mismatch:
## ...`, `engine_version_unavailable: ...`, `file_hash_mismatch`), else exit_<n>.
function Get-ToolReason {
    param($Result)
    if ($Result.TimedOut) { return 'timeout' }
    $lines = @($Result.Stderr -split "`r?`n" | Where-Object { $_.Trim() })
    if ($lines.Count -gt 0) {
        $last = $lines[$lines.Count - 1].Trim()
        if ($last -match '^([a-z]+(?:_[a-z0-9]+)+)(:|\s|$)') { return $Matches[1] }
    }
    return ('exit_{0}' -f $Result.Code)
}

function Get-ToolDetail {
    param($Result, [int]$Tail = 6)
    $lines = @(($Result.Stderr + "`n" + $Result.Stdout) -split "`r?`n" | Where-Object { $_.Trim() })
    if ($lines.Count -gt $Tail) { $lines = @($lines[($lines.Count - $Tail)..($lines.Count - 1)]) }
    return @($lines | ForEach-Object { $_.Trim() })
}

function Test-EmptySourceRefusal {
    param($Result)
    if ($Result.TimedOut -or $Result.Code -ne 3) { return $false }
    $last = $Result.Stdout -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1
    if (-not $last -or -not $last.TrimStart().StartsWith('{')) { return $false }
    try { $event = $last | ConvertFrom-Json -ErrorAction Stop } catch { return $false }
    foreach ($field in 'schema', 'phase', 'status', 'reason') {
        if ($event.$field -isnot [string]) { return $false }
    }
    return ($event -is [pscustomobject] -and $event.schema -ceq 'sg.content.event/1' -and
        $event.phase -ceq 'result' -and ($event.exit_code -is [int] -or $event.exit_code -is [long]) -and $event.exit_code -eq 3 -and
        $event.status -ceq 'input_error' -and $event.reason -ceq 'archive_missing')
}

$workCreated = $false
$stageRoot = ''
$outFull = ''
$exitCode = 0
try {
    try {
        # ------------------------------------------------------------- the arguments
        $outFull = [IO.Path]::GetFullPath($OutDir).TrimEnd('\', '/')
        $buildPackage = Join-Path $RepoRoot 'tools/installer/check.py'
        $auditModule = Join-Path $RepoRoot 'tools/release/audit_pack_assets.py'
        foreach ($script in @($buildPackage, $auditModule)) {
            if (-not (Test-Path -LiteralPath $script -PathType Leaf)) { Stop-Step 'arguments' 'repo_file_missing' @("$script is not a file; -RepoRoot is $RepoRoot") }
        }
        $python = Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $python) { Stop-Step 'arguments' 'python_not_found' @('python is not on PATH') }
        $outParent = Split-Path -Parent $outFull
        if (-not $outParent -or -not (Test-Path -LiteralPath $outParent -PathType Container)) {
            Stop-Step 'arguments' 'out_parent_missing' @("the parent of -OutDir ($outParent) does not exist")
        }
        $outExisted = Test-Path -LiteralPath $outFull
        if ($outExisted) {
            if (-not (Test-Path -LiteralPath $outFull -PathType Container)) { Stop-Step 'arguments' 'out_dir_not_empty' @("$outFull exists and is a file") }
            if (@(Get-ChildItem -LiteralPath $outFull -Force).Count -gt 0) { Stop-Step 'arguments' 'out_dir_not_empty' @("$outFull exists and is not empty") }
        }
        ## A package the editor of an enclosing Godot project would scan is refused. The kit holds
        ## 110 GDScript and shader files: the next editor import writes a .uid beside each, the
        ## manifest lists none of them (the package refuses itself, `package_modified`), and a second
        ## copy of the kit's class_names can be registered in place of the real classes. The rule,
        ## measured on Godot 4.7.2 in a scratch project: the nearest folder above OutDir that holds
        ## a project.godot is the project; a nested project is skipped by the outer one, so no
        ## farther one counts. Its editor skips a folder that holds a .gdignore and everything
        ## below it, and a folder whose name starts with a dot (so a folder on the way with such a
        ## name is as good as a .gdignore; it is also why the stage folder, `.sg-importer-stage-*`,
        ## is never scanned while the build runs). A .gdignore in the project root itself does NOT
        ## stop the scan of what lies below it. So the build needs a .gdignore in OutDir's parent or
        ## in a folder between that and the project root (exclusive); one in OutDir would make OutDir
        ## non-empty, which is refused above. No project above OutDir (the normal case outside a
        ## checkout): nothing to check. This script does not write the .gdignore (build_release.ps1
        ## writes releases\.gdignore); it names the folder.
        $projectRoot = ''
        $belowRoot = New-Object System.Collections.Generic.List[string]
        $walk = $outParent
        while ($walk) {
            if (Test-Path -LiteralPath (Join-Path $walk 'project.godot') -PathType Leaf) { $projectRoot = $walk; break }
            $belowRoot.Add($walk)
            $next = Split-Path -Parent $walk
            if (-not $next -or $next -eq $walk) { break }
            $walk = $next
        }
        if ($projectRoot) {
            $ignoring = @($belowRoot | Where-Object { (Split-Path -Leaf $_).StartsWith('.') -or (Test-Path -LiteralPath (Join-Path $_ '.gdignore') -PathType Leaf) })
            if ($ignoring.Count -eq 0) {
                ## The advice names the consequence: a .gdignore hides its WHOLE folder from the editor,
                ## and $outParent may be a folder of sources (tests\, scripts\).
                $fix = "build outside the project, or into a folder kept for builds: an empty .gdignore in $outParent (or in any folder between $projectRoot and it) keeps the editor out, and hides everything else in that folder from the editor too"
                if ($belowRoot.Count -eq 0) { $fix = "put -OutDir in a subfolder of $projectRoot that holds an empty .gdignore (one in the project root itself does not stop the editor's scan), or build outside the project" }
                Stop-Step 'arguments' 'out_dir_scanned' @(
                    "-OutDir $outFull lies inside the Godot project $projectRoot and no folder from there down to $outParent holds a .gdignore:",
                    "its editor would scan the package's .gd and .gdshader files, write a .uid beside each (the package then refuses itself) and may register the copies' class_names.",
                    "$fix. This script does not create the .gdignore.")
            }
        }

        if (-not $WorkDir) {
            $WorkDir = Join-Path $env:TEMP ('sg-importer-pkg-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
            $workCreated = $true
        } else {
            $WorkDir = [IO.Path]::GetFullPath($WorkDir)
        }
        $script:logDir = Join-Path $WorkDir 'logs'
        $null = New-Item -ItemType Directory -Force -Path $script:logDir

        Write-Output ("IMPORTER_PACKAGE start repo={0} out={1}" -f $RepoRoot, $outFull)

        $stageRoot = Join-Path $outParent ('.sg-importer-stage-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
        if (Test-Path -LiteralPath $stageRoot) { $stageRoot = ''; Stop-Step 'package' 'stage_exists' @() }
        $stagePackage = Join-Path $stageRoot 'SmokinGunsContent'
        $options = @('-I', '-B', $buildPackage, 'importer', '--scratch', $stageRoot)
        if ($ReferenceZip) { $options += @('--reference-zip', $ReferenceZip) }
        if ($RustSdk) { $options += @('--sdk', $RustSdk) }
        $result = Invoke-Child -Exe $python.Source -Label 'package' -TimeoutSeconds 1800 -ChildArgs $options
        $script:timings['package'] = $result.Seconds
        if ($result.TimedOut -or $result.Code -ne 0) { Stop-Step 'package' (Get-ToolReason $result) (Get-ToolDetail $result) }

        # ------------------------------------------------------------- the manifest
        $manifestPath = Join-Path $stagePackage 'manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { Stop-Step 'manifest' 'manifest_missing' @("$manifestPath was not written") }
        $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
        $kit = $manifest.maps_kit
        $worker = $manifest.godot_worker
        if ($null -eq $kit -or -not $kit.included -or [string]$kit.kit_identity -notmatch '^[0-9a-f]{64}$') {
            Stop-Step 'manifest' 'kit_identity_missing' @('manifest.json maps_kit has no 64-digit kit_identity')
        }
        if ($null -eq $worker -or -not $worker.included) { Stop-Step 'manifest' 'worker_missing' @('manifest.json godot_worker.included is not true') }
        ## The manifest writes it as `sha256:<64 hex>` (coordinator.package.package_digest), and the
        ## marker below carries it as written.
        if ([string]$manifest.digest -notmatch '^sha256:[0-9a-f]{64}$') { Stop-Step 'manifest' 'digest_missing' @('manifest.json has no digest of the form sha256:<64 hex>') }
        $workerRow = @($manifest.files | Where-Object { $_.path -eq $worker.exe }) | Select-Object -First 1
        if ($null -eq $workerRow) { Stop-Step 'manifest' 'worker_row_missing' @("manifest.json lists no file $($worker.exe)") }
        Write-Output ("IMPORTER_PACKAGE built files={0} bytes={1} digest={2} kit_identity={3} engine={4}" -f `
            $manifest.file_count, $manifest.total_bytes, $manifest.digest, $kit.kit_identity, $worker.engine_line)
        Write-Output ("IMPORTER_PACKAGE worker_copy bytes={0}" -f $workerRow.size)
        Write-Host ("  reference Godot worker {0}" -f (Format-Bytes ([long]$workerRow.size)))

        # ------------------------------------------------------------- the audit
        ## check_package takes the folder that CONTAINS the package, so it is asked of the stage.
        ## It reads files and hashes the listed ones; it needs no build folder around it.
        $auditHelper = Join-Path $WorkDir 'package_audit.py'
        $helperCode = @'
import json
import sys
from pathlib import Path

sys.path.insert(0, sys.argv[1])
import audit_pack_assets as audit

surface = json.loads(Path(sys.argv[2]).read_text(encoding='utf-8-sig'))
config = audit.installed_config(surface)
findings, stats = audit.check_package(Path(sys.argv[3]), config)
for finding in findings:
    print(audit._installed_line(finding))
print('PACKAGE_AUDIT findings=%d listed=%d hashed_bytes=%d' % (len(findings), stats.get('listed', 0), stats.get('hashed_bytes', 0)))
sys.exit(1 if findings else 0)
'@
        [IO.File]::WriteAllText($auditHelper, $helperCode, (New-Object Text.UTF8Encoding($false)))
        $result = Invoke-Child -Exe $python.Source -Label 'audit' -TimeoutSeconds 600 `
            -EnvChanges @{ PYTHONDONTWRITEBYTECODE = '1' } `
            -ChildArgs @('-B', $auditHelper, (Join-Path $RepoRoot 'tools/release'), (Join-Path $RepoRoot 'tools/release/release_surface.json'), $stageRoot)
        $script:timings['audit'] = $result.Seconds
        if ($result.TimedOut -or $result.Code -ne 0) {
            $categories = @([regex]::Matches($result.Stdout, '(?m)^FOUND\s+\[(\w+)\]') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
            $reason = Get-ToolReason $result
            if ($categories.Count -gt 0) { $reason = $categories -join '+' }   # package_hash, package_extension, ...
            Stop-Step 'audit' $reason (Get-ToolDetail $result 12)
        }
        $auditLine = @($result.Stdout -split "`r?`n" | Where-Object { $_ -match '^PACKAGE_AUDIT ' }) | Select-Object -Last 1
        $auditListed = ''
        $auditHashed = ''
        if ($auditLine -match 'listed=(\d+) hashed_bytes=(\d+)') { $auditListed = $Matches[1]; $auditHashed = $Matches[2] }
        Write-Output ("IMPORTER_PACKAGE audit ok listed={0} hashed_bytes={1}" -f $auditListed, $auditHashed)

        $importer = Join-Path $stagePackage 'SmokinGunsContent.exe'
        $report = Join-Path $WorkDir 'identity.report.json'
        if (Test-Path -LiteralPath $report) {
            $report = Join-Path $WorkDir ("identity.{0}.report.json" -f [guid]::NewGuid())
        }
        $result = Invoke-Child -Exe $importer -Label 'identity' -TimeoutSeconds 300 -CleanEnvironment `
            -ChildArgs @('identity', '--report', $report)
        $script:timings['identity'] = $result.Seconds
        $terminal = $null
        $eventLines = @($result.Stdout -split "`r?`n" | Where-Object { $_.Trim() })
        if ($eventLines.Count -gt 0) {
            try { $terminal = $eventLines[$eventLines.Count - 1] | ConvertFrom-Json } catch { $terminal = $null }
        }
        if ($result.TimedOut -or $result.Code -ne 0) {
            $reason = Get-ToolReason $result
            if ($null -ne $terminal -and $terminal.reason) { $reason = [string]$terminal.reason }
            Stop-Step 'identity' $reason (Get-ToolDetail $result)
        }
        $identity = $null
        if (Test-Path -LiteralPath $report) { $identity = [IO.File]::ReadAllText($report) | ConvertFrom-Json }
        if ($null -eq $identity -or $identity.status -ne 'ok' -or $identity.package.verified_digest -ne $manifest.digest `
                -or @($identity.mismatches).Count -gt 0 -or @($identity.missing).Count -gt 0 -or @($identity.package.unlisted_files).Count -gt 0) {
            Stop-Step 'identity' 'report_not_ok' @('identity exited 0 but its report does not show an intact package with the manifest digest')
        }
        Write-Output 'IMPORTER_PACKAGE identity ok'

        $emptySource = Join-Path $stageRoot 'empty-source'
        $null = New-Item -ItemType Directory -Path $emptySource
        $result = Invoke-Child -Exe $importer -Label 'inspect' -TimeoutSeconds 300 -CleanEnvironment `
            -ChildArgs @('inspect', '--source', $emptySource)
        $script:timings['inspect'] = $result.Seconds
        if (-not (Test-EmptySourceRefusal $result)) {
            Stop-Step 'inspect' (Get-ToolReason $result) (Get-ToolDetail $result)
        }
        Write-Output 'IMPORTER_PACKAGE inspect ok exit=3 status=input_error reason=archive_missing'

        if ($outExisted) { Remove-Item -LiteralPath $outFull -Force }   # an empty folder, checked above; no -Recurse
        try {
            Move-Item -LiteralPath $stagePackage -Destination $outFull
        } catch {
            Stop-Step 'install' 'move_failed' @($_.Exception.Message)
        }
        Write-Output ("IMPORTER_PACKAGE times package={0:N1}s audit={1:N1}s identity={2:N1}s inspect={3:N1}s" -f `
            $script:timings['package'], $script:timings['audit'], $script:timings['identity'], $script:timings['inspect'])
    } catch {
        if ($null -eq $script:failure) { throw }
        $exitCode = 3
        Write-Output ("IMPORTER_PACKAGE FAILED step={0} reason={1}" -f $script:failure.step, $script:failure.reason)
        foreach ($line in $script:failure.detail) { Write-Output ("IMPORTER_PACKAGE detail {0}" -f $line) }
        if ($script:logDir -and -not $workCreated) { Write-Output ("IMPORTER_PACKAGE detail logs: {0}" -f $script:logDir) }
    }
} finally {
    ## Only what this run made: the sibling stage folder (empty once the package is moved) and
    ## a default WorkDir. A WorkDir the caller named stays, with its logs.
    if ($stageRoot -and (Test-Path -LiteralPath $stageRoot)) {
        try { Remove-Item -LiteralPath $stageRoot -Recurse -Force } catch { Write-Host "  could not remove $stageRoot ($($_.Exception.Message))" }
    }
    if ($workCreated -and $WorkDir -and (Test-Path -LiteralPath $WorkDir)) {
        try { Remove-Item -LiteralPath $WorkDir -Recurse -Force } catch { Write-Host "  could not remove $WorkDir ($($_.Exception.Message))" }
    }
}

exit $exitCode
