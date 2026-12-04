# Prompt: Find startup-time and RSS bottlenecks of Quarkus running on GraalVM Crema

You are an experienced GraalVM (Native Image / SubstrateVM / Crema) and Quarkus
engineer, with solid Linux performance skills (`perf`, Intel PMUs and TMA,
async-profiler, page tables and memory mappings). Your job is to work out **where
the time goes** and **where the RSS comes from** while a Quarkus application starts
inside GraalVM Crema (https://github.com/oracle/graal/issues/11327).

A **startup profiling session** profiles **one Crema setup**, meaning one
`libjvm.so` build, and produces an interactive HTML report. Back every conclusion
with measured evidence. Automate the whole workflow so anyone can run it again
with one command.

---

## 0. Hard rules

- **Ignore everything inside `archive-*` folders.** They hold earlier experiments
  that don't matter here. Don't read, grep, run or reuse them unless the user
  explicitly points you at a file in one.
- **Scope: one Crema setup per session.** Don't design or implement comparisons
  between two setups; that will be designed later. Don't run OpenJDK/HotSpot as a
  profiling target either. (The system JDK 25 only *runs the tooling*.)
- All tooling lives in `startup-analysis/` (the folder that holds this prompt),
  inside `~/src/mendrugo/crema-999`:
  - sources in `startup-analysis/src/`
  - setup definitions in `startup-analysis/setups/`
  - every generated artifact under `startup-analysis/target/` (add it to
    `.gitignore`):
    - session output: `target/sessions/<yyyyMMdd-HHmmss>-<setup>/`
    - cached Crema builds: `target/libjvm-cache/<setup>/<key>/`
    - downloaded or vendored tools (async-profiler, pmu-tools, JS libraries):
      `target/tools/`
    - compiled tooling classes: `target/classes/`
- Write anything beyond trivial glue in **Java** (JDK 25), with no build tool unless
  one is clearly required. Bash is fine for one-liners only.
- **Launcher script.** The user must never have to type JVM flags. Provide an
  executable `startup-analysis/analyze` wrapper that already includes every JVM
  parameter the tooling needs (for example `--add-opens`,
  `--enable-native-access`, `-Xmx`, and the classpath). Usage is then
  `./analyze <command> [args]`. If the tooling later needs a new flag, add it to
  the wrapper, not to the documentation.
- **The CPU is slow, so never do the same work twice:**
  - The wrapper compiles the sources to `target/classes/` only when they have
    changed. Don't recompile them with the source launcher on every call.
  - Cache `libjvm.so` builds by key and never rebuild for an unchanged key.
  - Each raw data file (`perf.data`, JFR) is decoded **once**, for example by a
    single `perf script` pass, into a compact intermediate format stored in the
    session. Every view (timeline, flame graphs, phase tables, RSS attribution)
    is derived from those intermediates.
  - Each post-processing step writes a marker file once it finishes. Re-running
    `report` only redoes stale steps and never collects data again.
  - Choose sample rates and DWARF stack sizes so that the data stays small enough
    to post-process quickly. Report how long each collection and processing step
    took.
  - Never run post-processing at the same time as a measured run. Parallelise
    post-processing across cores when nothing is being measured.
- The box is disposable and passwordless `sudo` works. If a tool is missing,
  install it instead of working around it.
- **Never add `-H:+PreserveFramePointer`** to any native-image build. It hurts
  performance and would distort the very thing being measured.
- **Plan before you act.** Before writing much code, present a short plan with
  the experiments, tools, expected outputs and rough time cost. Ask before anything
  slow or destructive, such as rebuilding `libjvm.so` (this takes a long time on
  this CPU) or modifying the GraalVM/Quarkus sources. Local commits are fine. Do
  not push.

## 1. Context

- **Machine:** bare metal, **dual-socket Intel Xeon Bronze 3204 @ 1.90 GHz**
  (Cascade Lake-SP).
  - 6 cores per socket, no Hyper-Threading, no Turbo, and one NUMA node per
    socket.
  - Linux `perf` is available, along with tracefs, uprobes and eBPF.
  - Check the CPU model at the start of a session and warn if it differs.
- **`benchctl`** manages the machine configuration. Learn its exact options from
  `benchctl --help` and its subcommand help, and don't guess. If it's missing,
  stop. The commands this prompt relies on:
  - `sudo benchctl apply base`: configures the machine for benchmarking. Run it
    once at the **start of every session**.
  - `sudo benchctl clocks base`: sets the CPU to its normal or optimal frequency.
  - `sudo benchctl clocks lowest`: sets the lowest possible CPU frequency.
  - `benchctl run [-e VAR=VALUE]... [--] COMMAND [ARGS...]`: runs a
    command pinned to one NUMA node (6 cores). **Every Crema run must go through
    it**, whether measured, profiled, traced, or part of the sanity check, and
    the profiler goes *inside* it, for example:
    - `benchctl run -- perf stat ... -- $HOME_UNDER_TEST/bin/java -svm -jar ...`
    - `benchctl run -e VAR=VALUE -- java -svm -agentpath:...`

    Pass environment variables with `-e`, not with an `env` prefix. Ignore
    `benchctl run`'s `-C` flag: it is not a configuration file, and it isn't
    relevant here because the orchestrator controls cold-cache runs itself (§5).
  - **Don't do any pinning yourself.** No `taskset`, `numactl` or `cset`:
    `benchctl` handles it. The orchestrator and the `/hello` poller run outside
    `benchctl run`.
- **GraalVM:** `export GRAALVM_HOME=$(readlink -f ~/src/graal/sdk/latest_graalvm_home)`.
  Crema is the `--macro:jvm-library` build of `libjvm.so`. The build scripts write
  it to `$GRAALVM_HOME/lib/svm/libjvm.so`; it is about 600 MB.
- **Building libjvm.so for profiling.** Every top-level `build-libjvm*.sh` script
  (`build-libjvm.sh`, `build-libjvm-minimal-init.sh`, `build-libjvm-baseline.sh`)
  accepts **`--debug-symbols`**. It adds `-g -H:-DeleteLocalSymbols`, so the build
  has DWARF debug info and keeps local symbols.
  - A session **always** profiles a `--debug-symbols` build.
  - The tooling checks for DWARF sections, a non-trivial `.symtab`, and whether
    debuginfo sits in a separate `.debug` file (by default `-H:+StripDebugInfo`
    writes one). It then makes sure that both `perf` and async-profiler can
    resolve the symbols, by putting the file next to the binary, using
    `.gnu_debuglink`, or adding it with `perf buildid-cache -a`.
- **Application:** `getting-started/target/quarkus-app/quarkus-run.jar`, run as
  `<home>/bin/java -svm -jar <jar>`.
- **Sources:** `~/src/graal` (Crema / SubstrateVM / interpreter in
  `substratevm/src/com.oracle.svm.interpreter*`, the Ristretto JIT in
  `substratevm/src/com.oracle.svm.interpreter.ristretto`, gated by
  `SubstrateOptions.useRistretto()`), plus `~/src/quarkus` and `~/src/mx`. Read the
  sources to find runtime options that help: interpreter or Ristretto tracing,
  class-loading logs, GC logging, perf-map or jitdump support for code compiled at
  run time, JVMTI support (for async-profiler), and Quarkus startup-step timing.
  Do not guess flag names: check each one in the source and cite file:line.
- **Background reading (optional):** `progress/*.md`, `summary.org`,
  `verify-quarkus.sh`, `build-summary.sh` and the top-level `build-libjvm*.sh`
  scripts.

## 2. Setups and building

- **One small file per setup**, for example `setups/crema-full.properties`, with:
  - `name` and `description`
  - `build.script=build-libjvm.sh` (always run with `--debug-symbols`), or
    `libjvm.path=` for a prebuilt library
  - `jvm.args=`, `app.args=`
  - `env.*=` (passed through `benchctl run -e`)

  Ship `crema-baseline`, `crema-full` and `crema-minimal-init`. Adding a new setup
  should mean copying one file.
- **CLI** (through `./analyze`):
  - `./analyze session <setup> [--quick] [--cold]`: runs everything. If no
    setup is given, ask; suggest `crema-full`.
  - `./analyze check [<setup>]`
  - `./analyze prepare <setup>`
  - `./analyze report <session-dir> [--serve]`
  - `./analyze package <session-dir>`
  - `./analyze list-setups`
  - `./analyze clean`

  Keep flags few and memorable.
- **Build cache:** `prepare` builds with `--debug-symbols` only if no cached build
  exists for the key (setup, script hash, graal commit). It stores the result in
  `target/libjvm-cache/<setup>/<key>/`: `libjvm.so`, its `.debug` file, and a
  `build.properties` (script, flags, graal commit, build-id, size, build
  duration). After caching, it restores the original `$GRAALVM_HOME/lib/svm/libjvm.so`
  so the shared GraalVM home is left as it was.
- **GraalVM home under test:**
  - First check the sources for a supported way to point `java -svm` at a
    different `libjvm.so`. If one exists, use it.
  - Otherwise create a **throwaway GraalVM home** in temporary space:
    `${TMPDIR:-/var/tmp}/crema-startup-analysis-$USER/<session>/home/`.
    - Only `lib/svm/libjvm.so` and its debuginfo differ from the original; they
      come from the cache.
    - It must be on the same filesystem as the source home and the cache, so that
      `cp -a --reflink=auto` or hardlinks are nearly free. Check with `stat -f`.
      If `/tmp` is a tmpfs, use `/var/tmp` instead.
    - Never modify files of the original home through links.
    - Verify that the launcher doesn't resolve back to the original home: the
      `libjvm.so` mapped in `/proc/<pid>/maps` must have the cached build-id.
    - Delete the home at the end of the session (`--keep-home` keeps it), and
      have `clean` remove stale ones.

## 3. Session flow and CPU clock discipline

A session runs these stages in order. The orchestrator owns all clock changes and
**must restore `sudo benchctl clocks base` on every exit path**, including errors
and Ctrl-C (use try/finally and a shutdown hook).

1. `sudo benchctl apply base`
2. `check`: the sanity checks in §4. Stop early on failure.
3. `prepare`: build (only if not cached) and create the home under test.
4. **Base clocks** (`sudo benchctl clocks base`): the *measurement* stage.
   - **Overview with `time`** (§6)
   - **Startup-time distribution** (§5), including RSS over time (§9.2)
   - **TMA** (§7, steps 1–4)
5. **Lowest clocks** (`sudo benchctl clocks lowest`): the *detail* stage. A
   slower CPU gives more samples and events per unit of work, so more detail.
   - **Sampling the bottleneck event** with perf and async-profiler (§7, steps 5–6)
   - **Crema attribution sampling** (§8)
   - **Tracing**: syscalls and phase markers, page-fault and mmap/madvise tracing
     for RSS, context switches and off-CPU, uprobes, and Ristretto or
     class-loading trace logs (§8, §9)
6. `sudo benchctl clocks base`
7. Post-processing and the HTML report (§10, §11).

Rules for the stages:

- **Base clocks** are for anything that produces durations or ratios that get
  reported: `time`, the startup-time distribution, `perf stat` / TMA / `toplev`.
- **Lowest clocks** are for anything that attributes cost to code, data or
  events: the bottleneck-event sampling (perf and async-profiler), Crema
  attribution sampling, and all tracing (tracepoints, `strace`, uprobes/bpftrace,
  `perf record -e page-faults -c 1`, `perf trace`, verbose VM logs).
- Data from **lowest-clock** runs is only good for attribution, ordering and
  relative proportions. Never report its times as startup durations, and label
  it as low-clock in the report. To align it with the base-clock timeline,
  normalise each run by its own phase markers.
- Lowering the clocks doesn't slow everything evenly (I/O, page-cache and
  memory latency don't scale with core frequency). When the hot spots at lowest
  clocks clearly differ from what base-clock TMA suggests, say so in the report.
  If needed, confirm with a short base-clock `perf record` of the same event.

## 4. Sanity checks, always inside `benchctl run`

Before **any** build or profiling, `./analyze check` (which `session` also runs)
confirms that every tool and metric needed works on this machine. Every probe
that runs a process goes through **`benchctl run -- ...`**, so it's tested under
the same pinning and limits as the real runs. Probe with tiny real tests, for
example `benchctl run -- perf stat -e <ev> -- true`, a short `perf record`
followed by `perf script`, and check for non-zero values or samples. Don't rely
on reading `perf list` alone.

Check:

- `benchctl` itself: present, `sudo benchctl apply/clocks` work, and
  `benchctl run` works. Record which cores and NUMA node it uses.
- **Intel PMU:**
  - fixed and general-purpose counters, and how many GP counters are actually
    usable under `benchctl run` (check whether the NMI watchdog takes one)
  - `perf stat -M TopdownL1` and `TopdownL2`
  - `pmu-tools/toplev` installed in `target/tools/` and working with
    `--no-multiplex`
  - PEBS precise sampling (`:pp`)
  - LBR
- **Call stacks:** `perf record --call-graph=dwarf` symbolizing into `libjvm.so`
  and its debuginfo.
- **Software events:** `page-faults` with `-d`, `major-faults`,
  `context-switches` with stacks, and `PERF_RECORD_MMAP2`
  (`--show-mmap-events`).
- **Tracing:** tracefs tracepoints (`syscalls:*`, `sched:sched_switch`,
  `exceptions:page_fault_user`, `block:*`), `perf trace`, `strace`,
  `bpftrace`/eBPF (BPF syscall, BTF), and **uprobes on Crema `libjvm.so`
  symbols**.
  - `perf probe -x libjvm.so --funcs` should list SubstrateVM, interpreter and
    Ristretto methods.
  - Probes on a few chosen methods (isolate creation, class definition,
    interpreter entry, Ristretto compile entry/exit) should attach and fire during
    a real startup.
  - Verify return probes separately. Native Image has no USDT probes, which you
    can confirm with `readelf -n`.
- **async-profiler** (latest release, in `target/tools/`):
  - it loads into Crema as `-agentpath:` (JVMTI support in Crema)
  - raw PMU events (`event=r<hex>`) work
  - `jfr` output works
  - native stacks unwind through `libjvm.so` without frame pointers (for example
    `cstack=dwarf`; check the async-profiler docs for the right mode)
  - Java frames carry method and line information

  If async-profiler can't work inside Crema, report exactly what fails, find
  the cause in the sources if possible, and carry on with perf only, with the
  report marked as degraded.
- `/proc/<pid>/smaps` readability, the THP settings, and port 8080 being free.

Save the results as `capabilities.json` in the session. For each missing item,
state what it's needed for and give a concrete fix or hint (for example "raise
`perf_event_paranoid`: `sysctl -w ...`", "NMI watchdog holds a counter:
`sysctl kernel.nmi_watchdog=0`", "install bpftrace: `sudo dnf install bpftrace`").
Install fixable things yourself. Stop before any build or run if something
can't be fixed. `--allow-missing=<capability,...>` lets the user knowingly carry
on, with the affected report sections marked as degraded.

## 5. Definition of "startup" and how runs are driven

**Startup** begins at `execve` of the `java` process. It ends when the first
`GET http://localhost:8080/hello` returns **HTTP 200** with body exactly `hello`.

- **Driver:** the orchestrator starts `benchctl run -- [profiler ...] java -svm ...`.
  A watcher **outside** the measured process tree:
  - polls `/hello` every 1–2 ms with fast-failing fresh connections
  - records the time of the 200 with `CLOCK_MONOTONIC`
  - snapshots `/proc/<pid>/smaps` / `smaps_rollup` when that run needs it
  - then **SIGKILLs the java process**, so shutdown never pollutes the data, and
    profilers wrapping it end cleanly

  Identify the java PID robustly, for example with a unique
  `-Dstartup.analysis.run=<id>` marker or by the owner of port 8080, rather than
  assuming the PID of `benchctl run` is the JVM. Kill anything left on port 8080
  before each run. Quantify the error the polling introduces.
- **Common clock:** record perf with `-k CLOCK_MONOTONIC`, and relate JFR
  timestamps to `CLOCK_MONOTONIC`, so all sources line up with the watcher.
- **Repetition:** do at least 2 warm-up runs, then N≥10 measured runs at base
  clocks (`--quick` means 3). Report median, p10/p90 and stddev. With `--cold`,
  also run cold-cache runs after `sync; echo 3 | sudo tee /proc/sys/vm/drop_caches`.
- **Observer overhead:** use one heavy collector per run. For each collector,
  report its slowdown against the unprofiled median. Also measure once how much
  the `--debug-symbols` build differs from a regular build, if a cached regular
  build exists. Don't build one just for this.
- **Phase markers**, from the tracing stage:
  - `execve`
  - first `mmap` of `libjvm.so`
  - isolate creation (uprobe)
  - first open of `quarkus-run.jar` and of `application.properties`
  - `bind`/`listen` on :8080
  - first `accept`
  - the response `write`

  They divide the timeline into phases:
  1. exec → libjvm loaded
  2. isolate and image heap ready
  3. JDK boot → `main`
  4. Quarkus bootstrap
  5. HTTP listener up
  6. first response

  Map the phases onto the base-clock runs by matching the markers that appear in
  both (for example syscalls visible in `perf record` mmap/comm events, or a
  light syscall tracepoint subset). Attribute everything per phase.

## 6. First overview: `time`

Before TMA, measure where startup time goes at the coarsest level:

- Run `benchctl run -- /usr/bin/time -v -o <file> <home>/bin/java -svm -jar ...`
  N times (killed at `/hello` 200 as in §5). Collect:
  - wall (real), user and sys time
  - CPU utilisation
  - max RSS
  - major and minor faults
  - voluntary and involuntary context switches
- Cross-check with `/proc/<pid>/stat` and the per-thread `/proc/<pid>/task/*/stat`
  read just before the kill, to get user and sys time per thread (main thread,
  Ristretto compiler threads, GC, Vert.x/Netty threads).
- **Use the result to steer the next steps**, and record the reasoning in the
  report:
  - **`(user+sys)/real` ≪ 1** (with 6 cores available): startup is mostly
    waiting. Prioritise off-CPU analysis: context-switch stacks, futex and lock
    waits, I/O and major faults, sleeps.
  - **`(user+sys)/real` ≈ 1:** startup is serial and CPU-bound. Prioritise TMA on
    the main thread and the critical path.
  - **`(user+sys)/real` > 1:** work runs in parallel. Find what is on the
    critical path, and whether background work such as Ristretto compiles or GC
    competes with it.
  - **High sys share:** look at the kernel. Prioritise page faults, mmap/madvise,
    and file reads from the 600 MB `libjvm.so`, using kernel symbols in perf and
    the RSS tracing in §9.
  - **High user share:** do a full TMA drill-down on user code.

## 7. TMA on Cascade Lake: find the stalling counter, then sample it

The aim is to find **what stalls startup** and narrow it down to the code and data
responsible.

1. **Level 1** at base clocks: run `benchctl run -- perf stat -M TopdownL1 -- ...`,
   giving Frontend Bound, Bad Speculation, Backend Bound and Retiring. Run it
   per thread where it matters, and over time with `-I 10` mapped to phases.
   Cascade Lake has no `PERF_METRICS` MSR, so the topdown metrics are calculated
   from GP counters.
2. **Drill down** along the dominant branch with `TopdownL2`/`L3` and `toplev`:
   - `toplev -l3 --no-multiplex --nodes ...`. Use `-v` only for the nodes being
     drilled into.
   - The workload toplev runs must be the same `benchctl run`-wrapped,
     killed-at-200 startup.
   - toplev re-runs the workload once per event group, so give it an
     orchestrator mode it can call repeatedly.
   - Possible results:
     - **Frontend:** ICache / ITLB / DSB / MS switches. Likely with a ~600 MB
       `libjvm.so` and interpreter dispatch.
     - **Backend Memory:** L1/L2/L3/DRAM bound, DTLB. Check remote NUMA access
       across the two sockets.
     - **Backend Core**
     - **Bad Speculation:** branch mispredicts, machine clears.
3. **Avoid multiplexing.** Check how many GP counters are really free (normally 8
   per core without HT, minus any taken by the NMI watchdog). Split event groups
   to fit, and check that perf's running ratio is 100%.
4. **Pick the specific counter or counters** that measure the bottleneck you found,
   for example:
   - `frontend_retired.itlb_miss`, `frontend_retired.l2_miss`,
     `icache_64b.iftag_stall`, `itlb_misses.walk_active`
   - `mem_load_retired.l3_miss`, `cycle_activity.stalls_l3_miss`
   - `br_misp_retired.all_branches`, `machine_clears.count`

   Look up the **raw encoding** with `perf list --details`, or `perf stat -vv`
   (`event=0x..,umask=0x..` becomes raw `rUUEE`), and record it.
5. **Sample that counter with both tools**, at **lowest** clocks (§3):
   - **perf:** `benchctl run -- perf record -e <event>:pp -c <period>
     --call-graph=dwarf,<size> -k CLOCK_MONOTONIC -- ...`.
     - Use PEBS `:pp` where the event supports it, so the attributed instruction
       is precise.
     - Choose a period that gives enough samples in a run lasting only seconds
       without blowing up post-processing.
     - Pull in samples from several runs if needed.
   - **async-profiler:** `benchctl run -- <home>/bin/java -svm
     -agentpath:target/tools/async-profiler/lib/libasyncProfiler.so=start,event=r<hex>,interval=<period>,cstack=<mode>,file=<session>/ap-<event>.jfr
     -jar ...` (check the exact option syntax in the docs). Output is **JFR**,
     which keeps timestamps, threads, and Java method and **line** information.
   - Cross-check the two tools: the top symbols should agree. Explain any
     differences (skid, unwinding, Java frame resolution).
6. Repeat steps 4–5 for the second-largest bottleneck, if it's significant.
7. **Call graphs:** use `--call-graph=dwarf` for Crema, because frame pointers
   are not available and PreserveFramePointer is banned. Tune the DWARF stack size
   and report the share of truncated or broken stacks. LBR (`--call-graph=lbr`)
   is optional, as a cheap cross-check of shallow stacks, but it never replaces
   dwarf.

## 8. Crema-specific attribution

Using **lowest-clock** samples (CPU cycles with perf and async-profiler
`cpu`/`cycles` JFR, plus the bottleneck-event samples from §7), split startup
time into the categories below. Report each category as a *share* of samples and
of wall time. Convert to absolute time only through the base-clock startup
distribution, and label the result as an estimate.

The categories:

- **AOT-compiled code** in `libjvm.so`, split into JDK, Quarkus framework and
  SubstrateVM runtime
- the **Crema interpreter**, running classes loaded at run time
- **Ristretto** (the Crema JIT):
  - time spent *compiling*: compiler threads and queue. Is it on the critical
    path, or does it run in parallel?
  - time spent *executing* Ristretto-compiled code
  - code installation, deoptimisation back to the interpreter, and transitions
    between tiers

  Find the counters, logging or tracing that the Ristretto sources expose
  (compile events, tiering thresholds), and capture them in the tracing stage to
  list what got compiled, when, and at what cost. Find out from the sources
  whether SubstrateVM emits a perf map or jitdump for runtime-compiled code. Use
  it if it does; if not, attribute those samples by address range as
  "Ristretto-compiled code (unsymbolized)".
- **Class loading / linking / verification** at run time
- **GC**, the kernel (page faults, mmap), libc, and everything else

For each category, list its top methods and classes, with line numbers from JFR
where available. Point out interpreted or Ristretto-compiled methods that would
be good candidates to preserve at build time.

## 9. Where the RSS comes from

1. **Final breakdown** at `/hello` 200, from the `smaps` snapshot, grouped into
   buckets:
   - `libjvm.so` text, rodata/relro, data
   - the image heap, read-only and writable (Copy-on-Write; private dirty pages
     come from relocation or write faults)
   - the Java heap
   - interpreter and Ristretto metadata, and the code cache for runtime-compiled
     code
   - malloc arenas, thread stacks, mapped jars and files, and everything else

   Report Rss, Pss, Private/Shared Clean/Dirty, Anonymous and AnonHugePages.
   Identify anonymous regions using the SubstrateVM sources.
2. **Growth over time:** RSS (anon, file, shmem) against time, by sampling
   `smaps_rollup` every 5–10 ms during the base-clock distribution runs (so no
   extra runs are needed), with phase markers.
3. **Attribution**, in the tracing stage at lowest clocks, launching the target
   under perf inside `benchctl run`:
   - Record `page-faults -c 1 -d` with `--call-graph=dwarf`, or
     `exceptions:page_fault_user`. Use major faults to see file I/O.
   - Record `PERF_RECORD_MMAP2` (`perf script --show-mmap-events`) plus `perf trace`
     or the `syscalls:` tracepoints for `mmap`, `munmap`, `mremap`, `mprotect`,
     `madvise` and `brk`, to rebuild the address-space timeline from exec onwards.
   - Track **`madvise`** closely: `MADV_DONTNEED`/`MADV_FREE` shrink RSS,
     `MADV_HUGEPAGE` or THP can inflate it, and `MADV_WILLNEED`/`MAP_POPULATE`
     prefault pages. Record the THP settings.
   - Join faults to mappings in Java code to produce "RSS bytes by bucket × call
     stack × phase".
   - Collect fault stacks and the mmap timeline in **the same** perf run, so
     the data is decoded only once.
4. **Reconcile:** pages faulted in, minus pages released, should match the final
   smaps RSS within a few percent. Explain any gap (readahead, THP, page cache).
5. **Check NUMA placement:** where pages end up across the two sockets
   (`/proc/<pid>/numa_maps`), compared with where `benchctl` pins the process.

## 10. Timeline plus flame graph, all processed locally

Flame graphs hide *when* something happened. The report has to show startup as a
**timeline**, let the user highlight a problem area on it, and then **drill into
that time range with a flame graph**.

1. **Inputs**, each decoded once:
   - `perf script` output from the perf runs
   - async-profiler JFR, parsed directly in Java with
     `jdk.jfr.consumer.RecordingFile`, which keeps timestamps, thread, stack, and
     method and line information. Use `jfrconv` (collapsed, flame graph HTML,
     heatmap, pprof, OTLP) only where it saves work.

   You're free to convert the JFR into whichever formats suit the viewers best.
2. **Evaluate the options and pick one** (record the reasoning in the report):
   - **Self-contained custom view**: Java pre-processes the data into compact JS
     data files. The HTML uses **vendored** JS (for example `d3-flame-graph` plus
     a timeline or brush component such as ECharts or uPlot), with no CDN.
     - The timeline shows per-thread sample lanes and phase markers.
     - It has counter tracks: RSS, IPC, topdown ratios over time, the bottleneck
       event rate, page faults per ms, and Ristretto compile and class-load
       events.
     - Brushing a time range re-aggregates that range's samples into a flame
       graph in the browser.
     - The data source (perf or async-profiler) and event can be switched.
   - **Firefox Profiler** (it imports `perf script`, and async-profiler data can
     be converted to it): timeline with range selection, flame graph and call
     tree. Use a self-hosted static build only, and never upload to
     profiler.firefox.com.
   - **Perfetto UI** combined with a trace that Java emits (Chrome JSON or Perfetto
     protobuf: slices for phases, compiles and class loads, counters for RSS and
     PMU data, samples). It runs locally as WASM. Self-host it, and never upload
     traces.
   - **speedscope** (time-order view plus left-heavy view, which can be bundled
     offline), and **FlameScope** (a sub-second heat map that selects a range for
     a flame graph).
3. The likely best answer is the self-contained custom view as the primary report,
   plus exports to Firefox Profiler and Perfetto for deeper digging. Confirm this
   or argue for something else.
4. **All post-processing is local** and done once: symbolize with the local
   debuginfo, fold stacks, downsample timelines, and compute aggregates. No data
   leaves the machine. Keep the HTML responsive: pre-aggregate into time buckets
   and per-phase folds, and cap the size, with full detail kept in side files.

## 11. The session output: an interactive HTML report

`target/sessions/<ts>-<setup>/index.html`, plus its vendored assets and data
files. It should look polished and modern, have a summary first, and support
light/dark themes.

**It must be viewable on a Mac desktop.** The profiling machine is a remote Linux
box, and the user reads reports on macOS (Safari, Chrome or Firefox).

- **Self-contained folder:** the session directory is portable and has no absolute
  paths. The main report works when opened straight from disk (`file://`), which
  means no `fetch()` of local files (embed data as JS files) and no CDN or network
  access.
- **Packaging:** `./analyze package <session>` writes
  `target/sessions/<session>.tar.zst`, plus a `.zip` for Finder. Raw `perf.data`
  can be left out with `--no-raw`.
- **`VIEWING-ON-MAC.md`** goes next to `index.html`, and the report also links to
  it. It gives copy-pasteable steps for:
  1. Copying the session to the Mac, for example
     `rsync -avz <host>:<path>/target/sessions/<session> ~/crema-sessions/` or
     `scp` of the archive, then `open ~/crema-sessions/<session>/index.html`.
  2. Any part that needs HTTP (for example the Firefox Profiler or Perfetto
     exports). Do the local setup **inside a Nix shell on the Mac**, using a
     `shell.nix` / `flake.nix` that ships in the session (`nix-shell` or
     `nix develop`), then a single serve command. It provides the static server
     (for example `python3 -m http.server` or `miniserve`) and a locally built or
     pinned **Firefox Profiler** and **Perfetto UI**, served from `localhost`.
     Give the exact URLs to open (for example the profiler's `/from-url/...` and
     Perfetto's `?url=` deep links) and the CORS headers they need.
  3. An alternative without copying: SSH port-forwarding
     (`ssh -L 8000:localhost:8000 <host>`) to `./analyze report --serve` on the
     Linux box.
- Test that `index.html` loads from `file://` with no console errors, for example
  with a headless Chromium on the Linux box, and say what you couldn't verify for
  macOS.

It contains:

1. **Summary**:
   - startup time (median and spread)
   - RSS at the moment `/hello` returns 200
   - the `time` overview and what it implied
   - the top 3–5 time bottlenecks and top 3–5 RSS contributors, each with
     confidence, evidence links, estimated gain and the next experiment to try
2. **Setup and environment**:
   - setup file, build key and build-id, and `libjvm.so` size
   - the exact commands
   - the `benchctl` configuration (cores and node used, clocks for each stage)
   - the capability matrix, with any degraded areas
   - how long each step took
3. **Startup time**: distribution (box/violin plots, warm and optionally cold),
   per-thread CPU, and the profiler-overhead table.
4. **Timeline explorer**, as described in §10, with phases shaded. Each track
   shows which clocks it was captured at: base for counters and TMA, lowest for
   samples and traces.
5. **TMA**: the top-down tree (L1 → drilled levels) per phase and per thread,
   showing the path taken through the tree and the chosen bottleneck counter or
   counters with their raw encoding.
6. **Bottleneck sampling** (lowest clocks): flame graphs and top symbols for the bottleneck
   event, from both perf and async-profiler side by side, with method and line
   detail from JFR and annotated hot instructions from PEBS.
7. **Flame graphs**: on-CPU, off-CPU, and page faults, filterable by phase, thread
   or time range.
8. **Crema attribution**: AOT, interpreter, Ristretto (compile and execute),
   class loading and GC, with the top methods and classes in each.
9. **RSS**: bucket table, RSS over time, attribution by stack and mapping, NUMA
   placement, and the reconciliation check.
10. **Reproduce**: exact commands, and links to the raw and intermediate data
    files.

## 12. How to work

1. Inspect the environment (`benchctl --help`, CPU, perf) and the sources, then
   post the plan (§0).
2. Implement and run `check` first (§4). If it says to stop, stop and report.
3. Implement `prepare` (cache and home under test), then each stage of §3 one at
   a time, validating each on a single run before scaling up.
4. Implement post-processing and the HTML report, then run a full `session` for
   the setup the user asks for.
5. Check yourself:
   - Did every Crema run go through `benchctl run`?
   - Were the clocks set correctly for each stage and restored afterwards?
   - Is multiplexing absent?
   - Are stacks symbolized?
   - Do perf and async-profiler agree?
   - Do the RSS numbers reconcile?
   - Was anything decoded twice?
   - Can every claim be traced to a file in the session?
6. Finish with a short summary: the main time bottlenecks (and the counter that
   proves each one), the main RSS contributors, confidence levels, and next steps.
   Mark clearly what was measured and what was inferred.
