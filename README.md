# Prime sieve (naive / tiling / OpenMP)

Three versions of the Sieve of Eratosthenes, built as Windows native code with one compiler,
MSVC `cl /O2 /openmp /Zi`, for every number reported here. Hardware counters come from
AMD uProf 6.0 (`AMDuProfPcm`) on a Ryzen 7 6800HS (Zen3+, 8C/16T, L1d 32KB/core,
L2 512KB/core, L3 16MB shared), with Hyper-V/WSL2 enabled.

## Files

| File | Purpose |
|---|---|
| `sieve.cpp` | 3 variants + self-test + driver that prints CSV |
| `build.ps1` | Finds `vcvars64.bat` via vswhere, then `cl /O2 /openmp /Zi /EHsc` → `sieve.exe` + `sieve.pdb` |
| `sweep.ps1` | Timing → `results/timing.csv` (naive, seg sweep 8KB–4MB, OpenMP sweep, thread scaling) |
| `uprof.ps1` | Counters, one variant per run → `results/uprof.csv` (raw data in `results/uprof/`) |
| `plot.py` | `results/segment_sweep.png`, `thread_scaling.png`, `counters_sweep.png` |

## Usage

```powershell
.\build.ps1
.\sieve.exe test
.\sweep.ps1
.\uprof.ps1
python plot.py
```

`sieve.exe` takes `naive <N> [reps]`, `seg <N> <segKB> [reps]`, `omp <N> <segKB> <threads> [reps]`
and prints `variant,N,segKB,threads,count,best_ms` (best of reps, allocation time included).

## Implementation

All variants use the same representation: a byte array holding odd numbers only
(index `i` ↔ `2i+1`), so the comparison is fair. Only the memory access order differs.

* **Naive**: one array of `(N+1)/2` bytes (500MB at N=1e9). Each prime crosses off
  `p*p, p*p+2p, ...` across the whole array.
* **Segmented (tiling)**: base primes ≤ √N found serially, then segments of `segKB` are
  processed one at a time. `next[k]` keeps each prime's position across segments.
* **OpenMP**: base primes found serially, then `#pragma omp for schedule(dynamic) reduction(+:count)`
  over `int s` (MSVC OpenMP 2.0 needs a signed int loop variable). Each thread owns its buffer
  and recomputes every prime's start offset per segment (slot `j` is a multiple of `p` when
  `j ≡ (p-1)/2 mod p`).

## Correctness

`sieve.exe test` checks every variant (naive, seg 8KB/32KB/1MB, omp) at N = 0, 1, 2, 3, ..., 10⁶, 10⁷,
**π(10⁸) = 5,761,455** and **π(10⁹) = 50,847,534**, plus a 7-byte segment size that does not
divide the array evenly. All pass.

## Results (N = 10⁹, best of 5)

| Variant | Segment | Threads | Time | Speedup vs naive |
|---|---|---|---|---|
| naive | – | 1 | 4111 ms | 1× |
| segmented | 32KB | 1 | 462 ms | 8.9× |
| OpenMP | 128–192KB | 16 | 56 ms | 73× |

Thread scaling (OpenMP, seg 32KB): 1→455, 2→245, 4→135, 8→73, 16→61 ms
(7.5× at 16 threads; little gain past 8 threads because those are SMT threads on 8 physical cores).

![segment sweep](results/segment_sweep.png)

### Counters (uProf)

| Variant | Seg | IPC | L1 DC miss /1k inst | L2 miss (DC) /1k inst | DRAM fill /1k inst |
|---|---|---|---|---|---|
| naive | – | 0.22 | 159 | 118 | 124 |
| seg | 16KB | 3.05 | 3.5 | 0.004 | ~0 |
| seg | 32KB | 3.16 | 12.9 | 0.002 | ~0 |
| seg | 64KB | 3.01 | 70.4 | 0.003 | ~0 |
| seg | 512KB | 2.64 | 96.7 | 2.3 | 0.007 |
| seg | 1MB | 2.53 | 97.2 | 42.1 | ~0 |
| omp 16T | 512KB | 1.34 | 95.2 | 34.6 | 0.06 |
| omp 16T | 1MB | 1.06 | 93.9 | 48.2 | 1.3 |
| omp 16T | 2MB | 0.12 | 91.2 | 59.2 | 28.4 |

![counters](results/counters_sweep.png)

### Reading the graphs

1. **Naive is memory-bound**: IPC 0.22, 124 DRAM fills per 1000 instructions. Every prime walks
   the full 500MB, and the stride is too large for the prefetcher to help. It is ~9× slower than
   segmented even though it retires fewer instructions.
2. **L1d knee (32KB → 64KB)**: L1 misses jump from 12.9 to 70 per 1000 instructions and IPC drops
   from 3.16 to 3.0, but time barely changes: out-of-order execution and prefetch hide L2 latency.
   Segments smaller than 32KB are slower for a different reason: every segment loops over all
   ~3400 base primes, and most large primes do not land in the segment at all, so per-segment
   overhead dominates.
3. **L2 knee (512KB → 1MB)**: L2 misses jump from 2.3 to 42 per 1000 instructions; serial time
   rises from ~475 to ~520 ms. The 16MB L3 still holds the data, so DRAM fills stay near zero.
4. **OpenMP L3 knee (1MB → 2MB)**: 16 threads × their own buffers exceed the 16MB L3 once
   seg > 1MB. DRAM fills jump from 1.3 to 28 per 1000 instructions, IPC falls from 1.06 to 0.12,
   and time goes from 80 to 755 ms, slower than the single-thread version. The serial curve does
   not show this; it only appears when both curves are compared.
5. OpenMP IPC (~1.7) is per logical CPU. Two SMT threads share one core, so IPC per physical
   core is about 3.4.

## Measuring with uProf on this machine

* Hyper-V (root partition) **does not block** core PMCs: `info --system` reports
  `Core PMC: Yes (6 counters per core)` and counting works. Memory Integrity and Hyper-V can stay on.
* This Ryzen has no L3/DF/UMC PMCs and no IBS, so L1/L2 misses and "DC fill from local memory"
  stand in for LLC misses.
* `AMDuProfCLI collect` with event-based sampling (`--config cpi`, `data_access`) is refused:
  `Only timer-based profiling (TBP) is available when WSL2 is enabled.` Function-level hotspots
  with event sampling need WSL2/Hyper-V turned off temporarily. Timer-based sampling works now,
  and the PDB from `/Zi` resolves function names (`sieve_segmented(...)` in `report.csv`):
  `AMDuProfCLI collect --config tbp -o results\uprof_tbp .\sieve.exe seg 1000000000 32 1 3`
  then `AMDuProfCLI report -i results\uprof_tbp` (point at the folder given to `-o`, not a subfolder).
* `AMDuProfPcm collect` counts events but crashes with `0xC0000409` while writing the session's
  system section (suspected cause: the non-ASCII computer name, which also appears in the output
  file names; not proven). `uprof.ps1` therefore uses `AMDuProfPcm top`, which writes CSV every
  256 ms without problems.

### Mapping `perf stat` events

| perf | uProf metric | PMC |
|---|---|---|
| `cycles` | Cycles Not in Halt | PMCx076 |
| `instructions` | Retired Instructions | PMCx0C0 |
| `L1-dcache-load-misses` | L2 Access from DC Miss | PMCx060 |
| `cache-misses` | L2 Miss from DC Miss | PMCx064 |
| `LLC-load-misses` | DC Fills From Local Memory | PMCx043 |

IPC = instructions / cycles

### Limits of the counter numbers

* uProf on Windows counts per CPU, not per process. Single-thread runs are pinned to logical
  CPU 4 (`ProcessorAffinity`) and only CPU 4 is counted; OpenMP runs count all 16 CPUs. Other
  work that happens to run on the same CPUs is included.
* The 3 metric groups are multiplexed onto 6 counters and scaled back. Isolated jumps
  (e.g. seg 128KB, L2 miss 2.7) are likely noise; rerun before drawing conclusions.
* Only intervals with utilization ≥ 90% of the run's maximum are summed (this drops the partial
  first and last intervals).
