# Timing sweep -> results\timing.csv. Wall-clock only; counters come from uprof.ps1.
param([UInt64]$N = 1000000000, [int]$Reps = 5, [int]$Threads = [Environment]::ProcessorCount)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
New-Item -ItemType Directory -Force results | Out-Null
$out = "results\timing.csv"
"variant,N,segKB,threads,count,best_ms" | Out-File -Encoding ascii $out

function Invoke-Sieve { $line = & .\sieve.exe @args; if ($LASTEXITCODE) { throw "sieve $args failed" }; $line; $line | Out-File -Append -Encoding ascii $out }

$segs = 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096

Invoke-Sieve naive $N ([Math]::Min($Reps, 3))
foreach ($kb in $segs) { Invoke-Sieve seg $N $kb $Reps }                     # tiling sweep (serial)
foreach ($kb in $segs) { Invoke-Sieve omp $N $kb $Threads $Reps }            # tiling sweep (all threads)
foreach ($t in 1, 2, 4, 8, 12, 16) { if ($t -le $Threads) { Invoke-Sieve omp $N 32 $t $Reps } }  # thread scaling
Write-Host "wrote $out"
