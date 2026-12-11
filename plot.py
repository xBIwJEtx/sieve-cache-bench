"""Plot results/timing.csv (+ results/uprof.csv if present) -> results/*.png"""
import csv, os, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

D = os.path.join(os.path.dirname(os.path.abspath(__file__)), "results")
L1D_KB, L2_KB, L3_KB = 32, 512, 16384


def load(name):
    p = os.path.join(D, name)
    if not os.path.exists(p):
        return []
    with open(p, newline="") as f:
        return list(csv.DictReader(f))


def cache_lines(ax):
    for kb, lab in ((L1D_KB, "L1d 32KB"), (L2_KB, "L2 512KB")):
        ax.axvline(kb, color="gray", ls=":", lw=1)
        ax.text(kb, ax.get_ylim()[1], " " + lab, va="top", fontsize=8, color="gray")


def ticks(ax, xs):
    ax.set_xscale("log", base=2)
    ax.set_xticks(xs)
    ax.set_xticklabels([f"{x / 1024:g}M" if x >= 1024 else f"{x}K" for x in xs], rotation=45, fontsize=8)


t = load("timing.csv")
if not t:
    sys.exit("no results/timing.csv: run sweep.ps1 first")
N = t[0]["N"]
naive = [float(r["best_ms"]) for r in t if r["variant"] == "naive"]
seg = [(int(r["segKB"]), float(r["best_ms"])) for r in t if r["variant"] == "seg"]
nthr = max(int(r["threads"]) for r in t)
omp = {}  # segKB -> best ms; thread-scaling run repeats one size, keep the faster
for r in t:
    if r["variant"] == "omp" and int(r["threads"]) == nthr:
        k = int(r["segKB"])
        omp[k] = min(omp.get(k, 1e300), float(r["best_ms"]))
omp = sorted(omp.items())
xs = [k for k, _ in seg]

# 1) segment-size sweep
fig, ax = plt.subplots(figsize=(8, 4.5))
ax.plot(*zip(*seg), "o-", label="segmented, 1 thread")
if omp:
    ax.plot(*zip(*omp), "s-", label=f"OpenMP, {nthr} threads")
if naive:
    ax.axhline(naive[0], color="C3", ls="--", label=f"naive ({naive[0]:.0f} ms)")
ax.set_yscale("log")
ticks(ax, xs)
ax.set_xlabel("segment size (bytes of sieve buffer)")
ax.set_ylabel("time (ms, best of reps)")
ax.set_title(f"Sieve of Eratosthenes, N={int(N):.0e}, MSVC /O2")
cache_lines(ax)
if omp:  # all threads' buffers together fill the shared L3 here
    ax.axvline(L3_KB / nthr, color="C1", ls=":", lw=1)
    ax.text(L3_KB / nthr, ax.get_ylim()[0], f" L3 16MB / {nthr} thr", va="bottom", fontsize=8, color="C1")
ax.legend(fontsize=8, loc="upper center")
ax.grid(alpha=0.3, which="both")
fig.tight_layout()
fig.savefig(os.path.join(D, "segment_sweep.png"), dpi=150)

# 2) thread scaling (rows with segKB of the scaling run = most common omp segKB over threads)
scale = {}
for r in t:
    if r["variant"] == "omp":
        scale.setdefault(int(r["segKB"]), []).append((int(r["threads"]), float(r["best_ms"])))
kb, pts = max(scale.items(), key=lambda kv: len(kv[1]))
best = {}
for th, ms in pts:
    best[th] = min(best.get(th, 1e300), ms)
pts = sorted(best.items())
if len(pts) > 1 and pts[0][0] == 1:
    base = pts[0][1]
    fig, ax = plt.subplots(figsize=(6, 4))
    th = [p[0] for p in pts]
    ax.plot(th, [base / p[1] for p in pts], "o-", label=f"OpenMP, seg {kb}KB")
    ax.plot(th, th, "k:", lw=1, label="ideal")
    ax.axvline(8, color="gray", ls=":", lw=1)
    ax.text(8, 1, " 8 physical cores", fontsize=8, color="gray")
    ax.set_xlabel("threads")
    ax.set_ylabel("speedup vs 1 thread")
    ax.legend(fontsize=8)
    ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(os.path.join(D, "thread_scaling.png"), dpi=150)

# 3) hardware counters from uProf (uprof.ps1)
U = load("uprof.csv")
u = sorted((r for r in U if r["variant"] == "seg"), key=lambda r: int(r["segKB"]))
uo = sorted((r for r in U if r["variant"] == "omp"), key=lambda r: int(r["segKB"]))
if u:
    kx = [int(r["segKB"]) for r in u]
    fig, axs = plt.subplots(3, 1, figsize=(8, 10), sharex=True)
    for rows, mk, lab in ((u, "o-", "seg 1 thread"), (uo, "s--", f"OpenMP {uo[0]['threads'] if uo else ''} thr")):
        if not rows:
            continue
        x = [int(r["segKB"]) for r in rows]
        axs[0].plot(x, [float(r["IPC"]) for r in rows], mk, label=lab + " (IPC per logical CPU)")
        for i, (col, name) in enumerate((("L1_DC_miss_pti", "L1 DC miss"), ("L2_miss_from_DC_pti", "L2 miss (DC)"),
                                         ("DC_fill_mem_pti", "DC fill from DRAM"))):
            ax = axs[1] if rows is u else axs[2]
            ax.plot(x, [float(r[col]) for r in rows], mk, color=f"C{i}", label=name)
    axs[0].set_ylabel("IPC")
    axs[1].set_title("segmented, 1 thread", fontsize=9)
    axs[2].set_title("OpenMP, all threads", fontsize=9)
    for a in axs[1:]:
        a.set_ylabel("per 1000 instructions")
        a.set_yscale("symlog", linthresh=0.01)
    for a in axs:
        a.legend(fontsize=8)
        a.grid(alpha=0.3, which="both")
        cache_lines(a)
    if uo:
        axs[2].axvline(L3_KB / int(uo[0]["threads"]), color="C1", ls=":", lw=1)
    ticks(axs[2], kx)
    axs[2].set_xlabel("segment size")
    axs[0].set_title(f"AMD uProf counters, N={int(u[0]['N']):.0e}")
    fig.tight_layout()
    fig.savefig(os.path.join(D, "counters_sweep.png"), dpi=150)

print("plots written to", D)
