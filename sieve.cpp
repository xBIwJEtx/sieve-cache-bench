// Prime sieve: naive vs segmented (tiled) vs OpenMP.
// Build (x64 Native Tools prompt):  cl /O2 /openmp /Zi /EHsc sieve.cpp
// All variants use the same odd-only byte array: index i <-> number 2i+1.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cmath>
#include <chrono>
#include <vector>
#include <algorithm>
#include <string>
#include <omp.h>

typedef uint64_t u64;
typedef int64_t i64;

// Number of odd-only slots for [1..N].
static u64 slots(u64 n) { return n == 0 ? 0 : (n + 1) / 2; }

static u64 isqrt(u64 n) {
    u64 r = (u64)std::sqrt((double)n);
    while (r * r > n) --r;
    while ((r + 1) * (r + 1) <= n) ++r;
    return r;
}

static u64 count_bytes(const uint8_t* a, u64 len) {
    u64 c = 0;
    for (u64 i = 0; i < len; ++i) c += a[i];
    return c;
}

// Odd primes 3..limit (serial, small).
static std::vector<uint32_t> base_primes(u64 limit) {
    std::vector<uint32_t> out;
    if (limit < 3) return out;
    std::vector<uint8_t> s(slots(limit), 1);
    for (u64 p = 3; p * p <= limit; p += 2)
        if (s[p / 2])
            for (u64 j = p * p / 2; j < s.size(); j += p) s[j] = 0;
    for (u64 i = 1; i < s.size(); ++i)
        if (s[i]) out.push_back((uint32_t)(2 * i + 1));
    return out;
}

// ---- Variant 1: naive Eratosthenes over one big array -------------------
__declspec(noinline) u64 sieve_naive(u64 n) {
    if (n < 2) return 0;
    u64 sz = slots(n);
    std::vector<uint8_t> s(sz, 1);
    s[0] = 0;  // 1 is not prime
    for (u64 p = 3; p * p <= n; p += 2)
        if (s[p / 2])
            for (u64 j = p * p / 2; j < sz; j += p) s[j] = 0;
    return 1 + count_bytes(s.data(), sz);  // +1 for the prime 2
}

// ---- Variant 2: segmented sieve, serial ---------------------------------
__declspec(noinline) u64 sieve_segmented(u64 n, u64 seg_bytes) {
    if (n < 2) return 0;
    u64 sz = slots(n);
    std::vector<uint32_t> primes = base_primes(isqrt(n));
    std::vector<u64> next(primes.size());
    for (size_t k = 0; k < primes.size(); ++k) next[k] = (u64)primes[k] * primes[k] / 2;

    std::vector<uint8_t> seg(seg_bytes);
    u64 count = 1;  // the prime 2
    for (u64 lo = 0; lo < sz; lo += seg_bytes) {
        u64 hi = std::min(lo + seg_bytes, sz), len = hi - lo;
        memset(seg.data(), 1, len);
        for (size_t k = 0; k < primes.size(); ++k) {
            u64 p = primes[k], j = next[k];
            for (; j < hi; j += p) seg[j - lo] = 0;
            next[k] = j;
        }
        if (lo == 0) seg[0] = 0;  // 1 is not prime
        count += count_bytes(seg.data(), len);
    }
    return count;
}

// ---- Variant 3: OpenMP segmented sieve ----------------------------------
// Base primes serial; segments handed out with schedule(dynamic).
// Each thread owns its buffer and recomputes start offsets per segment.
__declspec(noinline) u64 sieve_omp(u64 n, u64 seg_bytes, int threads) {
    if (n < 2) return 0;
    u64 sz = slots(n);
    std::vector<uint32_t> primes = base_primes(isqrt(n));
    const uint32_t* P = primes.data();
    const int np = (int)primes.size();
    const int nseg = (int)((sz + seg_bytes - 1) / seg_bytes);
    i64 count = 1;  // the prime 2

#pragma omp parallel num_threads(threads)
    {
        std::vector<uint8_t> seg(seg_bytes);  // private per thread
        uint8_t* b = seg.data();
#pragma omp for schedule(dynamic) reduction(+:count)
        for (int s = 0; s < nseg; ++s) {  // MSVC OpenMP 2.0: signed int loop var
            u64 lo = (u64)s * seg_bytes;
            u64 hi = std::min(lo + seg_bytes, sz), len = hi - lo;
            memset(b, 1, len);
            for (int k = 0; k < np; ++k) {
                u64 p = P[k];
                u64 j = p * p / 2;  // first slot to clear: p*p
                if (j >= hi) break;  // primes are ascending
                if (j < lo) {
                    // slot j holds a multiple of p iff j == (p-1)/2 (mod p)
                    u64 r = (lo + p - (p - 1) / 2) % p;  // (lo - (p-1)/2) mod p
                    j = lo + (r ? p - r : 0);
                }
                for (; j < hi; j += p) b[j - lo] = 0;
            }
            if (lo == 0) b[0] = 0;
            count += (i64)count_bytes(b, len);
        }
    }
    return (u64)count;
}

// ---- Driver --------------------------------------------------------------
static int self_test() {
    struct { u64 n, pi; } t[] = {
        {0, 0}, {1, 0}, {2, 1}, {3, 2}, {4, 2}, {5, 3}, {9, 4}, {10, 4},
        {25, 9}, {49, 15}, {100, 25}, {121, 30}, {1000, 168}, {65537, 6543},
        {1000000, 78498}, {10000000, 664579}, {100000000, 5761455},
        {1000000000, 50847534}};
    u64 segs[] = {8 * 1024, 32 * 1024, 1 << 20};
    int fail = 0;
    for (auto& c : t) {
        u64 got[5] = {sieve_naive(c.n), 0, 0, 0, 0};
        int k = 1;
        for (u64 sb : segs) got[k++] = sieve_segmented(c.n, sb);
        got[4] = sieve_omp(c.n, 32 * 1024, omp_get_max_threads());
        for (int i = 0; i < 5; ++i)
            if (got[i] != c.pi) {
                printf("FAIL n=%llu variant#%d got %llu want %llu\n",
                       (unsigned long long)c.n, i, (unsigned long long)got[i],
                       (unsigned long long)c.pi);
                fail = 1;
            }
    }
    // odd segment size that does not divide the array, small N spanning many segments
    for (u64 n = 2; n < 3000; n += 37)
        if (sieve_omp(n, 7, 4) != sieve_naive(n) || sieve_segmented(n, 7) != sieve_naive(n)) {
            printf("FAIL small n=%llu\n", (unsigned long long)n);
            fail = 1;
        }
    puts(fail ? "SELF-TEST FAILED" : "self-test OK (pi(1e8)=5761455, pi(1e9)=50847534 on all variants)");
    return fail;
}

static void usage() {
    puts("usage:\n"
         "  sieve test\n"
         "  sieve naive <N> [reps]\n"
         "  sieve seg   <N> <segKB> [reps]\n"
         "  sieve omp   <N> <segKB> <threads> [reps]\n"
         "prints CSV: variant,N,segKB,threads,count,best_ms");
}

int main(int argc, char** argv) {
    if (argc < 2) { usage(); return 2; }
    std::string v = argv[1];
    if (v == "test") return self_test();
    if (argc < 3) { usage(); return 2; }

    u64 n = strtoull(argv[2], 0, 10);
    u64 segkb = 0;
    int threads = 1, reps = 1, ai = 3;
    if (v == "seg" || v == "omp") { if (argc <= ai) { usage(); return 2; } segkb = strtoull(argv[ai++], 0, 10); }
    if (v == "omp") { if (argc <= ai) { usage(); return 2; } threads = atoi(argv[ai++]); }
    if (argc > ai) reps = atoi(argv[ai]);
    if (v != "naive" && v != "seg" && v != "omp") { usage(); return 2; }
    if ((v != "naive" && segkb == 0) || threads < 1 || reps < 1) { usage(); return 2; }

    u64 count = 0;
    double best = 1e300;
    for (int r = 0; r < reps; ++r) {
        auto t0 = std::chrono::steady_clock::now();
        if (v == "naive") count = sieve_naive(n);
        else if (v == "seg") count = sieve_segmented(n, segkb * 1024);
        else count = sieve_omp(n, segkb * 1024, threads);
        double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        best = std::min(best, ms);
    }
    printf("%s,%llu,%llu,%d,%llu,%.3f\n", v.c_str(), (unsigned long long)n,
           (unsigned long long)segkb, threads, (unsigned long long)count, best);
    return 0;
}
