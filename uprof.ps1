# Hardware counters with AMD uProf (AMDuProfPcm), one variant per run -> results\uprof.csv
#
# Why `AMDuProfPcm top` and not `collect`: on this machine `collect` gathers counts but
# crashes (0xC0000409) while writing the session's system section; `top` writes its
# per-interval rows fine. AMDuProfCLI event sampling is blocked while WSL2 is on.
#
# Like `perf stat`, but counts are per CPU, not per process: single-thread runs are
# pinned to logical CPU $Cpu and only that CPU is counted; OpenMP runs count all CPUs.
# Only steady-state intervals (utilization >= 90% of the run's max) are summed, which
# drops the partial first/last interval. Naive's 500MB page-fault phase stays in (it is busy time).
#
# perf event          -> uProf metric used here (Zen3, no L3/DF PMC on this Ryzen)
# cycles              -> Cycles Not in Halt               (PMCx076)
# instructions        -> Retired Instructions             (PMCx0C0)
# L1-dcache-load-miss -> L2 Access from DC Miss (pti)     (PMCx060, L1D misses going to L2)
# cache-misses        -> L2 Miss from DC Miss (pti)       (PMCx064)
# LLC-load-misses     -> DC Fills From Local Memory (pti) (PMCx043, demand fills from DRAM)
param([UInt64]$N = 1000000000, [int]$Cpu = 4, [double]$TargetSec = 3)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$pcm = "C:\Program Files\AMD\AMDuProf\bin\AMDuProfPcm.exe"
$raw = "results\uprof"
New-Item -ItemType Directory -Force $raw | Out-Null
$nthreads = [Environment]::ProcessorCount

# best_ms from timing.csv decides reps so each run lasts about $TargetSec seconds
$timing = @{}
if (Test-Path results\timing.csv) {
    Import-Csv results\timing.csv | Where-Object { $_.N -eq "$N" } |
        ForEach-Object { $timing["$($_.variant)/$($_.segKB)/$($_.threads)"] = [double]$_.best_ms }
}

$cols = [ordered]@{
    instructions = 'Retired Instructions'
    cycles       = 'Cycles Not in Halt'
    util         = 'Utilization (%)'
    l1_pti       = 'L2 Access from DC Mis'
    l2_pti       = 'L2 Miss from DC Miss'
    mem_pti      = 'DC Fills From Local M'
}

function Read-Frames($file) {
    # each refresh starts with "CORE METRICS"; first column after the name is "System"
    $frames = @(); $f = $null
    foreach ($line in Get-Content $file) {
        if ($line -eq 'CORE METRICS') { if ($f) { $frames += $f }; $f = @{}; continue }
        if (-not $f -or $line -notmatch '\|') { continue }
        $parts = $line -split '\|'
        $name = $parts[0].Trim(); $val = 0.0
        if ([double]::TryParse($parts[1].Trim(), [ref]$val)) { $f[$name] = $val }
    }
    if ($f) { $frames += $f }
    $frames | Where-Object { $_.ContainsKey($cols.cycles) }
}

function Measure-Variant($variant, $segKB, $threads) {
    $key = "$variant/$segKB/$threads"
    $ms = if ($timing.ContainsKey($key)) { $timing[$key] } else { 500 }
    $reps = [Math]::Max(1, [int][Math]::Ceiling($TargetSec * 1000 / $ms))
    $a = switch ($variant) { 'naive' { "naive $N $reps" } 'seg' { "seg $N $segKB $reps" } 'omp' { "omp $N $segKB $threads $reps" } }
    $name = "$variant-$segKB-$threads"
    Write-Host "uprof: sieve $a"

    $p = Start-Process .\sieve.exe -ArgumentList $a -NoNewWindow -PassThru -RedirectStandardOutput "$raw\$name.out"
    $null = $p.Handle  # PS 5.1: ExitCode stays null unless the handle is opened early
    if ($threads -eq 1) { $p.ProcessorAffinity = [IntPtr](1 -shl $Cpu); $target = "core=$Cpu" }
    else { $target = "core=0-$($nthreads - 1)" }
    # top rejects -p together with -c, so run it for the expected duration plus margin
    $sec = [int][Math]::Ceiling($reps * $ms / 1000 * 1.5) + 2
    $ErrorActionPreference = 'Continue'  # PS 5.1 turns native stderr into errors
    & $pcm top -m ipc,l2,dc -c $target -I 256 -d $sec -o "$raw\$name.txt" *> "$raw\$name.log"
    $ErrorActionPreference = 'Stop'
    $p.WaitForExit()
    if (-not (Test-Path "$raw\$name.txt")) { throw "uProf failed for $name (see $raw\$name.log)" }
    if ($p.ExitCode -ne 0) { throw "sieve $a failed" }

    $fr = @(Read-Frames "$raw\$name.txt")
    if (-not $fr) { throw "no uProf frames for $name (see $raw\$name.log)" }
    $maxU = ($fr | ForEach-Object { $_[$cols.util] } | Measure-Object -Maximum).Maximum
    # shortcut: steady-state filter by utilization, misses short runs (< 1 interval); raise TargetSec if frames=0
    $st = @($fr | Where-Object { $_[$cols.util] -ge 0.9 * $maxU })
    $ins = ($st | ForEach-Object { $_[$cols.instructions] } | Measure-Object -Sum).Sum
    $cyc = ($st | ForEach-Object { $_[$cols.cycles] } | Measure-Object -Sum).Sum
    $w = { param($c) ($st | ForEach-Object { $_[$c] * $_[$cols.instructions] } | Measure-Object -Sum).Sum / $ins }
    $l1 = & $w $cols.l1_pti; $l2 = & $w $cols.l2_pti; $mem = & $w $cols.mem_pti
    [pscustomobject]@{
        variant = $variant; N = $N; segKB = $segKB; threads = $threads; reps = $reps; frames = $st.Count
        instructions = [uint64]$ins; cycles = [uint64]$cyc; IPC = [Math]::Round($ins / $cyc, 3)
        L1_DC_miss_pti = [Math]::Round($l1, 3); L2_miss_from_DC_pti = [Math]::Round($l2, 4); DC_fill_mem_pti = [Math]::Round($mem, 4)
        L1_DC_miss = [uint64]($l1 * $ins / 1000); L2_miss_from_DC = [uint64]($l2 * $ins / 1000); DC_fill_mem = [uint64]($mem * $ins / 1000)
    }
}

$segs = 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096
$rows = @()
$rows += Measure-Variant naive 0 1
foreach ($kb in $segs) { $rows += Measure-Variant seg $kb 1 }
foreach ($kb in $segs) { $rows += Measure-Variant omp $kb $nthreads }
$rows | Export-Csv -NoTypeInformation results\uprof.csv
$rows | Format-Table variant, segKB, threads, frames, IPC, L1_DC_miss_pti, L2_miss_from_DC_pti, DC_fill_mem_pti -AutoSize
