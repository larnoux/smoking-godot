## Tracks release progress from completed bundles and growing pack or ZIP files.
## Redirected Godot output arrives in bursts, so it cannot measure progress.


## A duration a person reads without counting digits. Seconds under a minute, because "0m 07s"
## for a seven-second step is a step that looks slower than it was.
##
## Every unit is floored, never rounded: `[int]` on a double ROUNDS in PowerShell, so 91 s read
## "2m 31s" and 3599 s read "60m 59s", and a heartbeat line could say less than the one before.
## Seconds are floored too, so a span is never longer than the time it measures.
function Format-Span {
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $span = [TimeSpan]::FromSeconds([math]::Floor($Seconds))
    if ($span.TotalHours -ge 1) { return ('{0}h {1:00}m' -f [long][math]::Floor($span.TotalHours), $span.Minutes) }
    if ($span.TotalMinutes -ge 1) { return ('{0}m {1:00}s' -f [long][math]::Floor($span.TotalMinutes), $span.Seconds) }
    return ('{0}s' -f $span.Seconds)
}


## What is left, from what the run has already spent. Linear extrapolation and nothing cleverer,
## because the inputs are near-uniform: every map takes about as long as the last one.
##
## Empty until at least one unit is done, and empty once the total is reached: an estimate from
## a sample of nothing is a guess presented as a measurement, and "~0s left" beside a step that
## is still running is a lie a reader will remember longer than the twenty right answers.
function Format-Eta {
    param([int]$Done, [int]$Total, [double]$Elapsed)
    if ($Done -le 0 -or $Total -le $Done -or $Elapsed -le 0) { return '' }
    return (', ~{0} left' -f (Format-Span (($Elapsed / $Done) * ($Total - $Done))))
}


## Bytes for a progress line. Coarser than build_release.ps1's own Format-Size on purpose: this
## one is read while it changes, and a figure whose last digits churn every second is harder to
## follow than one that steps.
function Format-Bytes {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N0} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}


## Block until `Running` says the work has finished, saying where it has got to meanwhile.
##
## `Tick` returns the line to show, or an empty string for "nothing worth saying yet". Whatever
## comes back non-empty is printed, and deciding what is worth saying belongs to the tick rather
## than here: comparing this function's own output against the previous line looked equivalent
## and was not, because a line carrying an estimate differs every second even while the thing it
## measures has not moved. The first draft printed sixteen lines for a three-map bake, fifteen of
## them the same two maps with the seconds ticking. A tick that reports progress therefore keeps
## its own last count -- in a `$script:` variable, since a scriptblock's assignments are its own
## -- and returns '' until that count changes.
##
## `Heartbeat` is what makes the difference between a slow step and a dead one visible: after
## that many seconds with no change, the elapsed time is printed anyway. Without it a step
## whose measure cannot move - an import, a single-file pack - would be exactly as silent as
## before, and the first map of a bake takes thirteen seconds during which nothing exists yet.
##
## Every line goes to the host, not to the success stream. `Invoke-Engine` returns an exit code
## through its own output, and progress written with Write-Output would be collected into that
## return value, so `$code` would come back as an array of sentences and every comparison
## against 0 would be wrong.
function Wait-While {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Running,
        [scriptblock]$Tick,
        [double]$IntervalSeconds = 0.7,
        [double]$HeartbeatSeconds = 20,
        [string]$Indent = '  '
    )
    $began = Get-Date
    $saidAt = $began
    while (& $Running) {
        Start-Sleep -Milliseconds ([int]($IntervalSeconds * 1000))
        $line = ''
        if ($Tick) { $line = [string](& $Tick) }
        if ($line) {
            Write-Host ($Indent + $line)
            $saidAt = Get-Date
        } elseif (((Get-Date) - $saidAt).TotalSeconds -ge $HeartbeatSeconds) {
            Write-Host ($Indent + ('working, {0} so far' -f (Format-Span ((Get-Date) - $began).TotalSeconds)))
            $saidAt = Get-Date
        }
    }
}


## Files this run wrote, counted rather than trusted: a path that was already on disk before
## `Since` is not progress, it is last week's work still sitting there. The same rule the lane
## check applies at the end of a bake, asked once a second instead of once.
##
## Returns a hashtable rather than a count because the caller wants the last name too - "17 of
## 22" says how far, and "dm_saloon" says the run is moving through real maps and not stuck
## re-writing one.
function Measure-Written {
    param([string[]]$Paths, [datetime]$Since)
    $done = 0
    $latest = ''
    $latestAt = $Since
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if ($null -eq $item -or $item.LastWriteTime -lt $Since) { continue }
        $done += 1
        if ($item.LastWriteTime -ge $latestAt) {
            $latestAt = $item.LastWriteTime
            $latest = $item.Name
        }
    }
    return @{ done = $done; latest = $latest }
}
