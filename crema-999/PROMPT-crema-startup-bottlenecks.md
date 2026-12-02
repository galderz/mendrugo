# Prompt: Find startup-time and RSS bottlenecks of Quarkus running on GraalVM Crema

You are an experienced GraalVM (Native Image / SubstrateVM / Crema) and Quarkus
engineer, with solid Linux performance skills (`perf`, PMUs, page tables and memory
mappings). Your job is to work out **where the time goes** and **where the RSS
comes from** while a Quarkus application starts inside GraalVM Crema
(https://github.com/oracle/graal/issues/11327). Back every conclusion with
measured evidence. Automate the whole workflow so anyone can run it again with
one command.

---

## 0. Hard rules

- **Do not open, read, grep, run or otherwise use** `ProfileStartup.java` or any file
  whose name matches `profile-startup-*`, anywhere on disk. Don't let any file you
  create match those names either. Your work must not depend on them in any way.
- Put all new artifacts in a fresh directory:
  `~/src/mendrugo/crema-999/startup-analysis/`. Inside it, sources go in `src/` and
  every run writes to a timestamped `results/<yyyyMMdd-HHmmss>/` folder.
- Write anything beyond trivial glue in **Java** (JDK 25). Use single-file
  source-launcher programs (`java Foo.java ...`) and no build tool unless one is
  clearly needed. Bash is fine for one-liners only.
- The box is disposable and passwordless `sudo` works. If a tool is missing,
  install it (for example `perf`, `pmu-tools`, `FlameGraph`/`inferno`, `AMD uProf`,
  `bpftrace`, `hyperfine`) instead of working around it.
- **Plan before you act.** Before writing much code, present a short plan with
  the experiments, tools, expected outputs and rough time cost. Ask before anything
  slow or destructive, such as rebuilding `libjvm.so` (it takes many minutes) or
  modifying the GraalVM/Quarkus sources. Local commits are fine. Do not push.

## 1. Context

- Working directory: `~/src/mendrugo/crema-999`. You may read `progress/*.md`,
  `summary.org`, `verify-quarkus.sh`, `benchmark.sh` and `build-libjvm*.sh` for
  background.
- GraalVM: `export GRAALVM_HOME=$(readlink -f ~/src/graal/sdk/latest_graalvm_home)`.
  Crema is the `--macro:jvm-library` build of `libjvm.so` at
  `$GRAALVM_HOME/lib/svm/libjvm.so`. It is about 600 MB and may already contain
  AOT-compiled Quarkus framework jars. Record its size, its build-id and whether it
  has symbols or debuginfo (`file`, `readelf -S`, `nm -D | wc -l`).
- Application: `getting-started/target/quarkus-app/quarkus-run.jar`.
  - Run on Crema: `$GRAALVM_HOME/bin/java -svm -jar <jar>`
  - Baseline: `/usr/lib/jvm/java-25-openjdk/bin/java -jar <jar>` (HotSpot)
- Sources: `~/src/graal` (Crema / SubstrateVM / interpreter), `~/src/quarkus`,
  `~/src/mx`. Read the sources to find runtime options that help, such as Crema or
  interpreter tracing, class-loading logs, `-XX:+PrintGC`-like flags, perf-map or
  debuginfo options, and Quarkus startup-step timing. Do not guess flag names:
  check each one in the source and cite file:line.
- Hardware: run `lscpu` and `/proc/cpuinfo` at the start of every run and pick the
  methodology from the result (see §4). On AMD, always assume Zen 2. The current box is an **AMD Ryzen
  Threadripper 3970X (Zen 2, family 17h)** with 32 cores, about 69 GB RAM, kernel
  7.x, `perf_event_paranoid=-1`, and the PMUs `cpu`, `ibs_op`, `ibs_fetch`,
  `amd_l3` and `amd_df`.

## 2. Definition of "startup"

Startup **begins** at `execve` of the `java` process. It **ends** when the first
`GET http://localhost:8080/hello` returns **HTTP 200** with body exactly `hello`.

- Measure that wall time from the outside with `CLOCK_MONOTONIC`. The Quarkus
  log line `started in X.XXXs` is only a secondary metric.
- Poll aggressively (every 1–2 ms, using a fresh connection that fails fast) so the
  polling itself adds no more than about 2 ms of error. Write down the polling
  overhead you measured.
- Every profiling window must cover **exactly** startup. Launch the target
  under `perf` (exec mode, not attach) so that every `mmap`, `madvise` and page
  fault from the first instruction is captured. Use
  `perf record/stat --control=fifo:ctl,ack` so the orchestrator disables or stops
  collection the moment `/hello` succeeds. Then snapshot `/proc/<pid>/smaps` and
  `smaps_rollup` **before** killing the process.
- Kill everything still bound to port 8080 before each run.

## 3. Best practices for profiling a run that lasts only seconds

Build these into the automation rather than just mentioning them:

1. **Repeat and report distributions.** Do at least 2 warm-up runs, then N≥10
   measured runs per configuration. Report median, p10/p90 and stddev. Flag any
   result whose difference from another is within the noise.
2. **Separate cold from warm.** Measure two variants:
   - Warm page cache (the default).
   - Cold, after `sync; echo 3 | sudo tee /proc/sys/vm/drop_caches`.
   With a file-backed `libjvm.so` this large, the cold result depends heavily on
   I/O.
3. **Reduce noise.** Set the CPU governor to `performance` if you can, pin with
   `taskset` to one CCX (look up the topology in `lscpu -e`), and keep the
   orchestrator and polling client on other cores. Disable ASLR only if you can
   show it matters. Record every setting in the report.
4. **Keep observer overhead low.** Use one tool per run: don't stack `strace`,
   `perf trace` and `perf record -g` in the same run. Each run's timing must also be
   compared with an unprofiled run, and the slowdown reported.
5. **Avoid multiplexing.** Zen 2 has 6 general-purpose core counters and Intel has
   4 or 8. A run lasting 1 s does not get enough samples per event when counters
   are multiplexed. Split event sets into groups that fit the hardware, run each
   group in its own pass, and check `perf stat`'s `(xx.xx%)` running ratio, which
   must be 100%.
6. **Look at time series, not just totals.** Use `perf stat -I 10` (10 ms
   intervals) to get IPC, stall and fault rates over time, and correlate them with
   startup phases.
7. **Sample at a high enough rate.** Use `-F 10000` or higher (check
   `perf_event_max_sample_rate`). Get call stacks with `--call-graph=fp` where
   frame pointers exist, and fall back to `dwarf` or `lbr` when they don't. Check
   whether the Native Image build preserved frame pointers. If stacks are broken,
   propose rebuilding with `-g` / `-H:+PreserveFramePointer` (as a plan item that
   needs approval).
8. **Count both on-CPU and off-CPU time.** Startup is wall time. Measure CPU time
   per thread (`perf stat --per-thread`, `perf sched timehist`, `perf trace -s`).
   Measure off-CPU and blocked time: sched_switch with stacks, block I/O,
   major faults, futex waits, and sleeps. Show how much of the wall time is
   single-threaded and serial.
9. **Find phase markers without changing the code.** Use syscall and tracepoint
   events as markers, for example:
   - `execve`
   - first `openat`/`mmap` of `libjvm.so`
   - first `openat` of `quarkus-run.jar` and of `application.properties`
   - `bind`/`listen` on :8080
   - `accept` of the first request
   - `write` of the response

   Add `uprobe`s on `libjvm.so` symbols where they help (isolate creation,
   `JavaMainWrapper`, the start of the interpreter). Divide the timeline into
   phases, for example:
   1. exec → libjvm loaded
   2. VM/isolate and image heap ready
   3. JDK boot → `main`
   4. Quarkus bootstrap
   5. HTTP listener up
   6. first response

   Attribute CPU samples, stalls, faults and RSS growth **per phase**.
10. **Compare against HotSpot** with the same methodology. For HotSpot JIT frames,
    use `-Xlog:startuptime`, `-Xlog:class+load` and
    `-XX:+UnlockDiagnosticVMOptions -XX:+DumpPerfMapAtExit` (or the perf-map
    equivalent). The interesting result is the *delta* between Crema and HotSpot,
    per phase.
11. **Crema-specific attribution.** Work out the split between time spent in
    AOT-compiled code (in `libjvm.so`), the **Crema interpreter** running
    classes loaded at run time, class loading/linking/verification, and GC. Use the
    Crema options you found in the sources to list *which* classes and methods
    are interpreted and how often. Those are candidates for preserving at build
    time.

## 4. Microarchitecture analysis: TMA, or the AMD Zen 2 equivalent

Detect the vendor in code and choose one of the following:

- **Intel:** Top-down Microarchitecture Analysis.
  - Start with `perf stat -M TopdownL1`, then drill into `TopdownL2`/`L3` along the
    dominant branch (Frontend Bound, Bad Speculation, Backend Bound/Memory/Core,
    Retiring).
  - Use `pmu-tools/toplev -l1..-l3 --no-multiplex`. Sample the events behind the
    bottleneck (for example `frontend_retired.*`, `mem_load_retired.*`) to find
    the code responsible.
- **AMD: assume AMD Zen 2 (family 17h, model ≥ 30h)**, which is the current
  box. Use the Zen 2 event set below for every AMD CPU. Do not build Zen 3/4/5
  code paths, and do not rely on `PipelineL1`/`PipelineL2` (they are Zen 4+
  only). If the CPU turns out not to be Zen 2, warn and continue with the Zen 2
  events that are available.
  Confirm with `perf list metricgroups` that `PipelineL1`/`L2` are absent, then
  build an **approximate top-down tree** from the Zen 2 events:
  - **Frontend:** `stalled-cycles-frontend`, `ic_fetch_stall.*` (back pressure,
    `dq_empty`, any), the `lpm_itlb*` groups, L1i/L2 instruction misses, and
    `bp_l1_tlb_miss_l2_*`.
  - **Backend:** `stalled-cycles-backend` (if exposed), the
    `de_dis_dispatch_token_stalls0/1.*` events (stalls on retire queue, scheduler,
    load/store queue and register file tokens), the `lpm_dtlb*` groups, and the
    `l2_cache`/`l3_cache` groups.
  - **Bad speculation:** `ex_ret_brn_misp`, the `branch_prediction` group, and
    `lpm_br*`.
  - **Retiring and overall:** `ex_ret_ops`, `ex_ret_instr`, cycles, IPC (the
    `lpm_upc` group).
  - **Precise attribution:** AMD IBS (`perf record -e ibs_op//` and `ibs_fetch//`,
    with `perf report --sort sym,dso` and the data-source and latency fields)
    to tie i-cache/iTLB and d-cache/dTLB misses to symbols and to data addresses
    (image heap, Java heap, metadata).
  - **Optional:** use AMD uProf (`AMDuProfCLI collect --config assess` / `ibs`)
    as a cross-check, if it installs cleanly.
  - Write down the formulas you used and their limits. These are approximations,
    not official TMA.
- Produce the tree **per phase** (using interval mode) and for the hottest DSOs
  and functions. One useful hypothesis to confirm or refute is that a ~600 MB
  `libjvm.so` with a large image heap makes Crema frontend-bound (iTLB/i-cache)
  and page-fault-bound during startup. Report what the data says, whichever way it
  points.

## 5. Where the RSS comes from

Answer two questions: "what makes up RSS at the moment `/hello` returns 200?" and
"which code paths made it grow?"

1. **Final breakdown.** Parse `/proc/<pid>/smaps` at the end of startup and group
   the mappings into these buckets:
   - `libjvm.so` text, rodata/relro, data
   - the image heap, both read-only and writable (Copy-on-Write; private dirty
     pages are relocation or write faults)
   - the Java heap (young/old chunks)
   - Crema runtime class metadata / interpreter structures
   - malloc arenas, thread stacks + guard pages, mapped jars and other files, and
     everything else

   For each bucket report Rss, Pss, Private_Clean/Dirty, Shared_Clean/Dirty,
   Anonymous and AnonHugePages. Use the Crema/SubstrateVM sources to identify
   anonymous regions (address-space reservation layout, heap chunk sizes).
2. **Growth over time.** Sample `smaps_rollup` every 5–10 ms during startup and
   draw RSS (anon, file, shmem) against time with the phase markers on top.
3. **Attribution with perf, launching the target under perf:**
   - Use `perf record` with `--call-graph` on `exceptions:page_fault_user` (it
     gives the faulting address and IP) or on `-e page-faults -c 1 -d`. Each
     first-touch minor fault adds one page (or one THP) to RSS. Major faults show
     file I/O.
   - Use the `PERF_RECORD_MMAP2` events that perf records (`perf script
     --show-mmap-events`), or `perf trace -e mmap,munmap,mremap,mprotect,madvise,brk
     --call-graph=fp`, to rebuild the address-space timeline from exec onwards.
     Note which code path created each mapping and with which flags.
   - Track **`madvise`** in particular: `MADV_DONTNEED`/`MADV_FREE` shrink RSS,
     `MADV_HUGEPAGE` and THP `always` can inflate it, and `MADV_WILLNEED` or
     `MAP_POPULATE` prefault pages. Record the THP settings
     (`/sys/kernel/mm/transparent_hugepage/*`).
   - Join each fault address with the mapping timeline in Java code. The output
     should be "RSS bytes by mapping bucket × call stack × phase", alongside flame
     graphs of page-fault stacks. Also try `perf trace --pf=all` and `perf mem`
     (or IBS with data addresses on AMD) where they add something.
4. **Reconcile.** Pages faulted in, minus pages released by `munmap` or `madvise`,
   should match the final smaps RSS within a few percent. Explain any gap, such as
   kernel readahead of file pages, THP, or pages shared with the page cache.
5. Do the same for HotSpot and report the Crema − HotSpot RSS delta per bucket.

## 6. Automation you need to deliver

Create `startup-analysis/src/CremaStartupAnalyzer.java` (helper classes are
allowed). It needs a CLI with sub-commands, for example `env`, `bench`, `uarch`,
`sample`, `offcpu`, `rss`, `report` and `all`, and should do the following:

- **Validate the environment:** `GRAALVM_HOME`, the jar, `perf` version and
  permissions, available PMUs and metric groups, frame pointers and symbols in
  `libjvm.so`, and the THP and governor settings. Print what is missing and how to
  install it.
- Choose event sets from the CPU vendor (§4: Intel TMA, or Zen 2 for any AMD), splitting them into
  groups that avoid multiplexing.
- Drive `perf` through control FIFOs and stop exactly at `/hello` 200, as defined
  in §2.
- Run every experiment N times for both Crema and HotSpot, warm and cold.
- Parse `perf stat -x,` / `-j` and `perf script` output in Java. Don't rely on
  Python scripts.
- Generate flame graphs: on-CPU, off-CPU, page faults, and IBS fetch/op.
- Write `results/<ts>/REPORT.md` containing:
  1. environment and settings
  2. startup time distribution, Crema vs HotSpot
  3. phase timeline
  4. CPU vs off-CPU split and thread breakdown
  5. the top-down (or AMD Zen 2 equivalent) tree per phase
  6. top functions and DSOs (AOT code vs interpreter vs kernel vs libc)
  7. top interpreted Java methods and runtime-loaded classes
  8. RSS breakdown table, RSS-over-time chart data, and RSS attribution by call
     stack
  9. a **ranked list of bottlenecks**, each with its evidence, estimated
     potential gain, and a concrete next experiment (for example preserving more
     packages or classes, image heap layout, huge pages for text, prefault or
     readahead, GC/heap sizing, Quarkus config)
  10. how to reproduce
- Make it idempotent and fail-fast, with clear logs. A full `all` run should finish
  in a reasonable time (state the estimate). A `--quick` mode should do a 3-run
  sanity pass.

## 7. How to work

1. Inspect the environment and the sources, then post the plan (§0).
2. Build the orchestrator step by step, and validate each sub-command on a single
   run before scaling up.
3. Run the full analysis and produce the report.
4. Check yourself:
   - Is profiler overhead quantified?
   - Is multiplexing absent?
   - Do the RSS numbers reconcile?
   - Can every claim in the report be traced to a file in `results/<ts>/`?
5. Summarise briefly: the top 3–5 time bottlenecks, the top 3–5 RSS contributors,
   confidence levels, and recommended next steps. Mark clearly what was measured
   and what was inferred.
