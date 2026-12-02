# Prompt: Find startup-time and RSS bottlenecks of Quarkus running on GraalVM Crema

You are an experienced GraalVM (Native Image / SubstrateVM / Crema) and Quarkus
engineer, with solid Linux performance skills (`perf`, PMUs, page tables and memory
mappings). Your job is to work out **where the time goes** and **where the RSS
comes from** while a Quarkus application starts inside GraalVM Crema
(https://github.com/oracle/graal/issues/11327).

Every session **compares two setups, A and B**, and produces an interactive HTML
report. Back every conclusion with measured evidence. Automate the whole workflow
so anyone can run it again with one command.

---

## 0. Hard rules

- **Ignore everything inside `archive-*` folders.** They hold earlier experiments
  that don't matter here. Don't read, grep, run or reuse them unless the user
  explicitly points you at a file in one.
- All tooling lives in `startup-analysis/` (the folder that holds this prompt),
  inside `~/src/mendrugo/crema-999`. Put sources in `startup-analysis/src/`,
  setup definitions in `startup-analysis/setups/`, and session output in
  `startup-analysis/sessions/<yyyyMMdd-HHmmss>-<A>-vs-<B>/`.
- Write anything beyond trivial glue in **Java** (JDK 25). Use single-file
  source-launcher programs (`java Foo.java ...`), with helper classes where
  needed, and no build tool unless one is clearly required. Bash is fine for
  one-liners only.
- The box is disposable and passwordless `sudo` works. If a tool is missing,
  install it (for example `perf`, `pmu-tools`, `strace`, `bpftrace`, `hyperfine`,
  or JS libraries you vendor locally) instead of working around it.
- **Never add `-H:+PreserveFramePointer`** to any native-image build. It hurts
  performance and would distort the very thing being measured.
- **Plan before you act.** Before writing much code, present a short plan with
  the experiments, tools, expected outputs and rough time cost. Ask before anything
  slow or destructive, such as rebuilding `libjvm.so` (it takes many minutes) or
  modifying the GraalVM/Quarkus sources. Local commits are fine. Do not push.

## 1. Context

- Working directory: `~/src/mendrugo/crema-999`. You may read `progress/*.md`,
  `summary.org`, `verify-quarkus.sh`, `benchmark.sh`, `build-summary.sh` and the
  top-level `build-libjvm*.sh` scripts for background.
- GraalVM: `export GRAALVM_HOME=$(readlink -f ~/src/graal/sdk/latest_graalvm_home)`.
  Crema is the `--macro:jvm-library` build of `libjvm.so`. The build scripts write
  it to `$GRAALVM_HOME/lib/svm/libjvm.so`; it is about 600 MB.
- **Building libjvm.so for profiling.** Every top-level `build-libjvm*.sh` script
  (`build-libjvm.sh`, `build-libjvm-minimal-init.sh`, `build-libjvm-baseline.sh`)
  accepts **`--debug-symbols`**. It adds `-g -H:-DeleteLocalSymbols`, so the build
  has DWARF debug info and keeps local symbols.
  - Crema setups **must** be profiled with a `--debug-symbols` build.
  - The tooling must check this before profiling. Check for DWARF sections, a
    non-trivial `.symtab`, and whether debuginfo sits in a separate `.debug` file
    (by default `-H:+StripDebugInfo` writes one). Then make sure `perf` can
    resolve it, by putting it next to the binary, using `.gnu_debuglink`, or
    adding it with `perf buildid-cache -a`.
  - A build with debug symbols may start slightly differently from a stripped
    one. Measure that difference once and report it.
- Application: `getting-started/target/quarkus-app/quarkus-run.jar`.
  - Run on Crema: `$GRAALVM_HOME/bin/java -svm -jar <jar>`
  - Run on HotSpot: `/usr/lib/jvm/java-25-openjdk/bin/java -jar <jar>`
- Sources: `~/src/graal` (Crema / SubstrateVM / interpreter in
  `substratevm/src/com.oracle.svm.interpreter*`, the Ristretto JIT in
  `substratevm/src/com.oracle.svm.interpreter.ristretto`, gated by
  `SubstrateOptions.useRistretto()`), plus `~/src/quarkus` and `~/src/mx`. Read the
  sources to find runtime options that help: interpreter or Ristretto tracing,
  class-loading logs, GC logging, perf-map or jitdump support for code compiled at
  run time, and Quarkus startup-step timing. Do not guess flag names: check each
  one in the source and cite file:line.
- Hardware: always detect it at run time (`lscpu`, `/proc/cpuinfo`). The current
  machine is an **AMD Ryzen Threadripper 3970X (Zen 2, family 17h)** with 32 cores,
  about 69 GB RAM, Fedora and kernel 7.x.
- **Execution environment:** usually an **incus container** (LXC). Observed so far
  in this container:
  - Core PMU counters work (`cycles`, `instructions`, `stalled-cycles-frontend`).
  - AMD IBS works (`ibs_op//`).
  - `perf_event_paranoid=-1`.
  - `/sys/kernel/tracing` is **not accessible, even with sudo**, so there are no
    `syscalls:*`, `sched:*`, `exceptions:*` or `syscalls`-based `perf trace`
    tracepoints.

  Don't take this list as complete. Verify it (see §3).

## 2. Comparing two setups (A vs B)

A session always profiles exactly two **setups**. Typical pairs:

- Crema vs HotSpot, for example `crema-full` vs `hotspot`
- Crema vs Crema, for example `crema-full` (built with `build-libjvm.sh`) vs
  `crema-minimal-init` (built with `build-libjvm-minimal-init.sh`), or vs
  `crema-baseline`

Make this easy to use:

- **Setup files:** use one small, readable file per setup, for example
  `setups/crema-full.properties`, with keys like:
  - `name` and `description`
  - `kind=crema|hotspot`
  - `build.script=build-libjvm.sh` (always run with `--debug-symbols`),
    `libjvm.path=` (a prebuilt alternative), or `java.home=`
  - `jvm.args=`, `app.args=`, `env.*=`

  Ship ready-made files for `hotspot`, `crema-baseline`, `crema-full` and
  `crema-minimal-init`. Adding a new setup should mean copying one file.
- **CLI**, for example:
  - `java src/StartupAnalyzer.java compare crema-full hotspot [--quick] [--cold]`
  - `... list-setups`
  - `... check`
  - `... prepare <setup>`
  - `... report <session-dir>`

  The default for `compare` is to run everything. Keep flags few and memorable.
- **Two Crema `libjvm.so` builds side by side.** The build scripts overwrite
  `$GRAALVM_HOME/lib/svm/libjvm.so`, so `prepare` must keep each build's output
  in a cache, keyed by setup, script hash and graal commit:
  `startup-analysis/libjvm-cache/<setup>/<key>/libjvm.so` plus its `.debug` file.
  It must also give each setup its own GraalVM home in which only `lib/svm/libjvm.so`
  (and its debuginfo) differ. Use a cheap overlay such as `cp -a --reflink=auto`
  (the filesystem is btrfs) or hardlinks. First check the sources for a supported
  way to point `java -svm` or native-image `-o` at a different library, and use it
  if one exists. Reuse cached builds, and only rebuild when the key changes (after
  asking, see §0).
- **Fairness:** interleave the A and B runs (ABAB…), never all of A followed by
  all of B. Use identical pinning, warm-up and environment for both. Record the
  exact command line, build key, `libjvm.so` size and build-id for each setup.

## 3. Sanity check first, and move to a VM if needed

Before **any** profiling, `check` must confirm that every metric the session needs
can actually be captured. Stop as early as possible if they can't.

1. **Probe each capability with a tiny real test**, not just by reading
   `perf list`. For example run `perf stat -e <ev> -- true`, a 0.1 s
   `perf record`, then `perf script`, and check that samples or values are
   non-zero. Check:
   - core PMU events, each event group from §5, and `-M` metric groups
   - IBS op/fetch
   - uncore PMUs (`amd_l3`, `amd_df`)
   - `perf record --call-graph=dwarf` producing symbolized stacks into
     `libjvm.so` and into its debuginfo
   - software events: `page-faults` with `-d` (data address), `major-faults`,
     `context-switches` with stacks
   - `PERF_RECORD_MMAP2` capture (`--show-mmap-events`)
   - tracefs tracepoints: `syscalls:*`, `sched:sched_switch`,
     `exceptions:page_fault_user`, `block:*`
   - `perf trace`, uprobes on `libjvm.so` symbols, eBPF (`bpftrace`)
   - `--control=fifo` support
   - `strace` and ptrace
   - `/proc/<pid>/smaps` readability
   - THP and cpufreq governor visibility and control
   - NUMA topology (`lscpu -e`, `numactl -H`)
2. **For each capability, record the result and any fallback** in a matrix:
   available, available through a fallback with the same fidelity (say which,
   for example `context-switches -g` instead of `sched:sched_switch`, or
   `page-faults -d` instead of `exceptions:page_fault_user`, or `strace -f -tt -T`
   for syscall markers instead of syscall tracepoints), or missing.
3. **Decide:**
   - If everything needed is available, or available through a fallback of equal
     fidelity, carry on in the container.
   - If something is missing that a **VM** would provide (typically tracefs
     tracepoints, uprobes or eBPF), stop **before** spending time on builds or
     runs. Print the capability matrix, explain what is missing and why it
     matters, and give step-by-step instructions to recreate the environment as
     an incus **VM** (`incus launch --vm ...` or the isx equivalent; work out the
     right command, and don't run anything on the host yourself). Include how to
     carry over `startup-analysis/`, the libjvm cache and the app, then end with a
     non-zero exit code. The same `check` must pass in the VM before profiling
     continues there.
   - Watch for trade-offs: a KVM guest on Zen 2 may **lose** IBS, uncore PMUs
     or some core events because of vPMU limits. Only recommend the VM if it
     gives a **superset** of what matters. Otherwise show both matrices and ask
     the user whether to split collection across environments (and label every
     metric with where it came from) or accept reduced coverage.
4. Save the matrix as `capabilities.json` in the session and show it in the HTML
   report.

## 4. Definition of "startup", and best practices for runs lasting only seconds

**Startup** begins at `execve` of the `java` process. It ends when the first
`GET http://localhost:8080/hello` returns **HTTP 200** with body exactly `hello`.

- Measure that wall time from the outside with `CLOCK_MONOTONIC`. The Quarkus log
  line `started in X.XXXs` is only a secondary metric.
- Poll every 1–2 ms with fast-failing fresh connections, and quantify the error
  this introduces. Kill anything still on port 8080 before each run.
- **Profiling window = startup exactly.** Launch the target under `perf` (exec mode,
  not attach) so every `mmap`, `madvise` and page fault from the first
  instruction is captured. Use `--control=fifo:ctl,ack` so the orchestrator stops
  collection the moment `/hello` succeeds. Snapshot `/proc/<pid>/smaps` and
  `smaps_rollup` **before** killing the process. Record perf with
  `-k CLOCK_MONOTONIC` so that perf timestamps, orchestrator timestamps and RSS
  samples share one clock.

Build these practices into the automation:

1. **Repeat and report distributions.** Do at least 2 warm-up runs, then N≥10
   measured runs per setup, interleaved. Report median, p10/p90 and stddev, and
   flag any A-vs-B difference that falls within the noise. `--quick` means 3 runs.
2. **Measure both warm and cold page cache.** For the cold variant, run
   `sync; echo 3 | sudo tee /proc/sys/vm/drop_caches` first, if the environment
   allows it (record whether it does).
3. **Pinning.** Pin the JVM to **2 cores on the same NUMA node** (and the same
   CCX, chosen from `lscpu -e`). Never pin to a single core: that serialises the
   JVM's background threads and is not representative. Keep the orchestrator and
   polling client on other cores of the same node. Set the governor to
   `performance` if you can. Record all of these settings.
4. **Keep observer overhead low.** Use one heavy collector per run and don't stack
   `strace`, `perf record -g` and IBS. For each collector, report its slowdown
   against the unprofiled median.
5. **Avoid multiplexing.** Zen 2 has 6 general-purpose core counters. Split event
   sets into groups that fit, run one group per pass, and check that perf's
   running ratio is 100%.
6. **Call graphs:**
   - For **Crema**, use `--call-graph=dwarf` (frame pointers are not available,
     and PreserveFramePointer is banned). Tune the stack dump size, for example
     `dwarf,32768`, and the sample rate, so that the data volume and perf's
     overhead stay acceptable. Report the share of truncated or broken stacks.
   - For **HotSpot**, frame pointers or dwarf are both fine, combined with
     `-XX:+UnlockDiagnosticVMOptions -XX:+DumpPerfMapAtExit` or a jitdump agent
     for JIT frames.
   - For code compiled **at run time by Ristretto**, find out from the sources
     whether SubstrateVM can emit a perf map or jitdump. Use it if it can; if not,
     attribute those samples to "Ristretto-compiled code (unsymbolized)" by
     address range.
7. **Look at time series, not just totals.** Use `perf stat -I 10` for IPC, stall
   and fault rates over time, and sample `smaps_rollup` every 5–10 ms.
8. **Count both on-CPU and off-CPU time.** Measure CPU time per thread. Measure
   off-CPU time: context switches with stacks, major faults and I/O waits, futex
   waits. Show how much of the wall time is serial.
9. **Phase markers, without changing the code.** Mark these events:
   - `execve`
   - first `mmap` of `libjvm.so`
   - first open of `quarkus-run.jar` and of `application.properties`
   - `bind`/`listen` on :8080
   - first `accept`
   - response `write`

   Use the best source the capability check allowed (tracepoints, then
   strace in a separate run aligned by relative time, then uprobes). Divide the
   timeline into phases, for example:
   1. exec → libjvm loaded
   2. isolate and image heap ready
   3. JDK boot → `main`
   4. Quarkus bootstrap
   5. HTTP listener up
   6. first response

   Attribute everything per phase.

## 5. Microarchitecture analysis: TMA, or the AMD Zen 2 equivalent

Detect the vendor in code:

- **Intel:** Top-down Microarchitecture Analysis.
  - Use `perf stat -M TopdownL1`, then `TopdownL2`/`L3` along the dominant branch.
  - Use `pmu-tools/toplev --no-multiplex` for the drill-down, and sample the
    events behind the bottleneck to find the code responsible.
- **AMD: assume AMD Zen 2 (family 17h, model ≥ 30h)** for any AMD CPU. Do not
  build Zen 3/4/5 code paths, and do not rely on `PipelineL1`/`PipelineL2`
  (Zen 4+ only). If the CPU is not Zen 2, warn and use whichever Zen 2 events
  exist. Build an **approximate top-down tree**:
  - **Frontend:** `stalled-cycles-frontend`, `ic_fetch_stall.*`, the `lpm_itlb*`
    groups, L1i/L2 instruction misses, and `bp_l1_tlb_miss_l2_*`.
  - **Backend:** `stalled-cycles-backend` (if exposed),
    `de_dis_dispatch_token_stalls0/1.*`, the `lpm_dtlb*` groups, and the
    `l2_cache`/`l3_cache` groups.
  - **Bad speculation:** `ex_ret_brn_misp`, the `branch_prediction` group, and
    `lpm_br*`.
  - **Retiring and overall:** `ex_ret_ops`, `ex_ret_instr`, cycles, IPC
    (`lpm_upc`).
  - **Precise attribution:** IBS (`ibs_op//`, `ibs_fetch//`) to tie i-cache/iTLB
    and d-cache/dTLB misses to symbols and data addresses (image heap, Java heap,
    metadata).
  - **Optional:** cross-check with AMD uProf.
  - Document the formulas and their limits. These are approximations, not
    official TMA.
- Produce the tree **per phase** and per hot DSO or function, **for both setups**,
  with the A-vs-B deltas. One hypothesis to test is that a ~600 MB `libjvm.so`
  with a large image heap is frontend-bound (iTLB/i-cache) and page-fault-bound at
  startup.

## 6. Crema-specific attribution

For Crema setups, split the startup time (CPU and wall) into these categories:

- **AOT-compiled code** in `libjvm.so`, separated into JDK, Quarkus framework and
  SubstrateVM runtime
- the **Crema interpreter**, running classes loaded at run time
- **Ristretto** (the Crema JIT):
  - time spent *compiling*, meaning Ristretto compiler threads and the compile
    queue. Is it on the critical path, or does it run in parallel?
  - time spent *executing* Ristretto-compiled code
  - code installation, deoptimisation back to the interpreter, and
    transitions between tiers

  Find the counters or logging that the Ristretto sources expose (for example
  compile events and tiering thresholds) and use them to list what got compiled,
  when, and at what cost.
- **Class loading / linking / verification** at run time
- **GC**, kernel time (page faults, mmap), libc, and everything else

For each category, list its top methods and classes. Point out interpreted or
Ristretto-compiled methods that would be good candidates to preserve at build
time. For HotSpot, give the analogous split (interpreter, C1/C2 compile threads,
JIT code, class loading, GC) so the two can be compared.

## 7. Where the RSS comes from

1. **Final breakdown** at `/hello` 200, from `smaps`, grouped into buckets:
   - `libjvm.so` text, rodata/relro, data
   - the image heap, read-only and writable (Copy-on-Write; private dirty pages
     come from relocation or write faults)
   - the Java heap
   - interpreter and Ristretto metadata, and the code cache for runtime-compiled
     code
   - malloc arenas, thread stacks, mapped jars and files, and everything else

   Report Rss, Pss, Private/Shared Clean/Dirty, Anonymous and AnonHugePages.
   Identify anonymous regions using the SubstrateVM sources.
2. **Growth over time:** RSS (anon, file, shmem) against time, with phase markers.
3. **Attribution with perf, launching the target under perf (exec mode):**
   - Record `page-faults` (`-c 1 -d`, using the call-graph mode from §4) or
     `exceptions:page_fault_user` where it's available. Use major faults to see
     file I/O.
   - Record `PERF_RECORD_MMAP2` (`perf script --show-mmap-events`), plus
     `perf trace -e mmap,munmap,mremap,mprotect,madvise,brk` or `strace` when
     tracepoints are missing, to rebuild the address-space timeline from exec
     onwards.
   - Track **`madvise`** closely: `MADV_DONTNEED`/`MADV_FREE` shrink RSS,
     `MADV_HUGEPAGE` or THP can inflate it, and `MADV_WILLNEED`/`MAP_POPULATE`
     prefault pages. Record the THP settings.
   - Join faults to mappings in Java code to produce "RSS bytes by bucket × call
     stack × phase".
4. **Reconcile:** pages faulted in, minus pages released, should match the final
   smaps RSS within a few percent. Explain any gap (readahead, THP, page cache).
5. Compute the **A − B delta per bucket**.

## 8. Timeline plus flame graph, all processed locally

Flame graphs hide *when* something happened. The report has to show startup as a
**timeline**, let the user highlight a problem area on it, and then **drill into
that time range with a flame graph**.

1. **Evaluate the options and pick one** (record the reasoning in the report):
   - **Self-contained custom view**: Java pre-processes the data into compact JSON.
     The HTML uses **vendored** JS (for example `d3-flame-graph` plus a timeline
     or brush component such as ECharts or uPlot), with no CDN.
     - The timeline shows per-thread sample lanes, phase markers, and counter
       tracks (RSS, IPC, page faults per ms, frontend/backend stall ratios, and
       Ristretto compile events).
     - Brushing a time range re-aggregates that range's samples into a flame
       graph in the browser.
     - A vs B are shown with aligned timelines and a differential flame graph.
   - **Firefox Profiler** (it imports `perf script` and has a timeline with
     range selection, a flame graph and a call tree). Self-host the static build
     locally. Never upload to profiler.firefox.com.
   - **Perfetto UI** combined with a trace that Java emits (Chrome JSON or Perfetto
     protobuf: slices for phases and compiles, counters for RSS and PMU data,
     samples). It runs locally as WASM. Self-host or vendor it, and never upload
     traces.
   - **speedscope** (time-order view plus left-heavy view, which can be bundled
     offline), and **FlameScope** (a sub-second heat map that selects a range for
     a flame graph).
2. The likely best answer is the self-contained custom view as the primary report,
   plus one-click "open in Firefox Profiler / Perfetto" exports for deeper digging,
   served from a local HTTP server that `report --serve` starts. Confirm this or
   argue for something else.
3. **All post-processing is local:** parse `perf script` (and IBS fields)
   in Java, symbolize with the local debuginfo, fold stacks, downsample timelines,
   and compute deltas, before any of it goes into the HTML. No data leaves the
   machine. Keep the HTML responsive: pre-aggregate into time buckets and per-phase
   folds, and cap the size, with full detail kept in side files.

## 9. The session output: an interactive HTML report

`sessions/<ts>-<A>-vs-<B>/index.html`, plus its vendored assets and data files,
must open offline or through `report --serve`. It should look polished and
modern, have a summary first, and support light/dark themes. It contains:

1. **Summary**:
   - A vs B startup time (median and spread)
   - RSS at the moment `/hello` returns 200
   - the top 3–5 time bottlenecks and top 3–5 RSS contributors, each with
     confidence, evidence links, estimated gain and the next experiment to try
2. **Setups**: commands, build keys, environment and pinning, and the
   capability matrix (with the reason for container vs VM).
3. **Startup time**: distributions (box/violin plots per setup, warm and cold),
   and the profiler-overhead table.
4. **Timeline explorer**, as described in §8, with A and B aligned and phases
   shaded.
5. **Flame graphs**: on-CPU, off-CPU, page faults, IBS fetch/op, and a
   differential A-vs-B view, all filterable by phase, thread or time range.
6. **Microarchitecture tree** per phase for A and B, with deltas.
7. **Crema attribution**: AOT, interpreter, Ristretto (compile and execute),
   class loading and GC, with the top methods and classes in each.
8. **RSS**: bucket table (A, B, delta), RSS over time, attribution by stack and
   mapping, and the reconciliation check.
9. **Reproduce**: exact commands, and links to the raw data files.

## 10. How to work

1. Inspect the environment and the sources, then post the plan (§0).
2. Implement and run `check` first (§3). If it says to stop, stop and report.
3. Implement `prepare` (builds with `--debug-symbols`, the cache, and the per-setup
   homes), then the collectors one by one, validating each on a single run.
4. Implement the HTML report, then run a full `compare` for the pair the user
   asks for. If the user names no pair, ask; suggest `crema-full` vs `hotspot`.
5. Check yourself:
   - Is profiler overhead quantified?
   - Is multiplexing absent?
   - Are stacks symbolized?
   - Do the RSS numbers reconcile?
   - Was A/B interleaved?
   - Can every claim be traced to a file in the session?
6. Finish with a short summary: the main time bottlenecks and RSS contributors,
   the A-vs-B differences, confidence levels, and next steps. Mark clearly what
   was measured and what was inferred.
