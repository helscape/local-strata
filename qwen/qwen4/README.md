# Qwen4-35B-A3B (`GSQ-RCO-IQ2_S`)

Strata preset and launchers for `qwen4-35b-a3b` at `GSQ-RCO-IQ2_S`, served on `http://127.0.0.1:6769/v1`.

## Reference hardware

- CPU: Intel Core i5-12400F (6C/12T)
- GPU: AMD Radeon RX 6700 XT (`gfx1031`, 12 GB VRAM)
- RAM: 16 GB (15.4 GiB reported by kernel), 7.7 GiB `zram0`
- Storage: T-FORCE 512 GB SATA SSD
- OS: Arch Linux, CachyOS kernel (`linux-cachyos-bore`)
- Engine: Strata `q4_lite` `0.1.81` HIP build for `gfx1031`
- System ROCm: `10.2.0` (`/opt/rocm/lib`)

## Launch

```bash
llm-qwen
llm-qwen status
llm-qwen stop
curl -s http://127.0.0.1:6769/health
```

`llm-qwen` generates `~/.local/state/strata/launch/<preset>.rocm.json` pointing `exe` at `strata-rocm` with `lib_dirs: ["/opt/rocm/lib"]`. If `/opt/rocm/lib/libamdhip64.so.7` is absent, it falls back to `strata launch --preset daily --no-tui --yes`.

## Config flags (`daily.json`)

- `"port": 6769`: avoids collisions with common `8080` dev servers.
- `"kv": "k8v4"`: INT8 keys + rotated Q4_0 values (2.25 GiB vs 2.84 GiB at 262K).
- `"vision": "cpu"`: enables CPU vision (auto-wired as elastic by `llm-qwen`).
- `--kv-grow`: elastic KV allocation as context grows, freeing VRAM for more expert slots.
- `--ram-keep-gib 4`: leaves 4 GiB RAM available while holding the hottest experts in page-locked RAM.
- `--vram-reserve-mib 1536`: leaves ~974 MiB kernel free VRAM on a loaded desktop (~759 MiB used by Hyprland, browser, `qs`, Spotify, kitty) while keeping 7,119 GPU expert slots and +0.50 GiB more free RAM than `2048`.
- `--conversation-cache-mib 0`: disables conversation parking to avoid SSD spill and RAM bloat for a single interactive session.
- `HSA_DISABLE_COREDUMP_ON_EXCEPTION=1`: prevents GPU exception coredump helpers from SIGPIPEing the engine.
- `STRATA_ADAPT_OVERLAP_RESIDENT=1`: overlaps adaptive expert swaps during resident RAM mode.
- `STRATA_KV_HOST_REGISTER=1`: registers KV host memory to reduce kernel migration stalls.
- `STRATA_NO_ARENA_THP=1`: stops Strata itself from requesting huge pages (`MADV_HUGEPAGE`).

## Quirks & root causes

### 1. Long-session RAM exhaustion (ROCm 7.13 leak)

The official `0.1.81-linux-x86_64-hip-rx6000` bundle ships ROCm `7.13`'s `libamdhip64.so.7`, which leaks ~50 B of host heap per `hipGraphLaunch` inside `Verifier::run` (`Niko1221/Strata#10165`). Over hours of coding this pushes `[heap]` up by several GiB, evicts the file-tier page cache, spikes disk reads up to 8x, and collapses decode from ~80 tok/s to ~20 tok/s.

Strata's `serve/server_parts/http_api.py:with_component_engine` prepends bundled ROCm `7.13` whenever `exe` starts with `component:`. Running through `strata-rocm` (an absolute path) bypasses that prepend and loads system ROCm `10.2.0` without touching signed engine files.

Measured A/B (`0.1.81`, 10 turns x 256 tokens):

| Metric | Bundled ROCm 7.13 | System ROCm 10.2.0 |
| --- | ---: | ---: |
| `[heap]` growth (10 turns) | +106.79 MiB | +0.02 MiB |
| `[heap]` growth per token | +42.71 KiB/tok | +0.01 KiB/tok |
| `RssAnon` growth (10 turns) | +112.64 MiB | +0.02 MiB |
| Post-145K 10-turn `[heap]` growth | not run | +0.00 MiB |
| Final `llm-qwen` run (10 turns) | not run | +1.48 MiB (+0.59 KiB/tok, 80.5 tok/s) |
| Median decode speed | 67.4 tok/s | 78.8 tok/s |
| Errors | 0 | 0 |

### 2. GPU pauses and model reloads (THP compaction + AMD KFD)

CachyOS defaults to `transparent_hugepage/enabled=always`, `defrag=defer+madvise`, and `khugepaged/defrag=1`. Under normal desktop memory churn, allocating 2 MiB huge pages triggers `kswapd` reclaim and compaction, firing `mmu_notifier` invalidations that suspend AMD KFD queues for seconds. A prolonged stall tripped Strata's verify timeout (`#267`) on Dec 22, auto-restarting the engine and forcing a full 114K-token re-read.

Note: `STRATA_KFD_QUIET*` env flags only apply to integrated gfx11 APUs (`gfx1103`, `gfx1150`, `gfx1151`), not `gfx1031`. Setting THP to `madvise` / `defrag=never` / `khugepaged/defrag=0` in `/etc/tmpfiles.d/99-thp.conf` plus `STRATA_NO_ARENA_THP=1` eliminates the pauses.

Measured A/B on the live server (`res=2048`, `k8v4`, ROCm `10.2.0`, identical prompts):

| Test run | THP setting | Median wall speed | GPU pauses | Total / max pause | `pgscan_kswapd` | `compact_migrate_scanned` |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 2 GiB churn (A) | `always` / `defer+madvise` / `1` | 45.8 tok/s | 7 | 20,848 ms / 9,921 ms | 4,270,319 | 191,780 |
| 2 GiB churn (B) | `madvise` / `never` / `0` | 80.3 tok/s | 0 | 0 ms | 0 | 0 |
| 2 GiB churn (C) | `never` / `never` / `0` | 87.7 tok/s | 0 | 0 ms | 0 | 0 |
| 3 GiB churn (B2) | `madvise` / `never` / `0` | 83.0 tok/s | 0 | 0 ms | 0 | 0 |
| 3 GiB churn (A2) | `always` / `defer+madvise` / `1` | 41.0 tok/s | 5 | 19,329 ms / 9,990 ms | 3,463,176 | 476 |
| 3 GiB churn (C2) | `never` / `never` / `0` | 84.2 tok/s | 0 | 0 ms | 0 | 0 |

Live verification on `llm-qwen` (`res=1536`, `STRATA_NO_ARENA_THP=1`, port `6769`, 2 GiB churn): the first cold run right after startup logged 1 brief `945 ms` pause (`pgscan_direct=400,920`, `compact=0` while reclaiming startup page cache with `free=1.1 GiB`); the follow-up warmed run (4 turns) logged 0 pauses (`75.0` to `83.8 tok/s`, `compact=0`).

### 3. Tiny side requests wipe prompt cache

With `--conversation-cache-mib 0`, a small side request (such as a 26-token title call) resets `reused=0` and can trigger `K/V trimmed to 8192 cells`. `STRATA_KV_GROW_HOLD=1` and `STRATA_KV_GROW_FLOOR=65536` do not prevent this. Avoid routing side requests to the same server.

### 4. `user_args` overrides `args` in Strata launch state

When editing `~/.local/state/strata/launch/daily.json` directly, always update `user_args` alongside `args`, `args_written`, and `args_derived`, then confirm the active flag in the engine startup log.

### 5. Vision on RX 6700 XT (CPU elastic vision)

The RX 6700 XT can run GPU vision (`strata-vision-hip` links cleanly to ROCm `10.2.0`), but Strata's `vision_reader.py` defaults to CPU vision under 24 GB VRAM (`GPU_MIN_VRAM_GB = 23.5`) because the GPU reader takes 1 to 1.4 GiB of VRAM away from the expert cache and desktop.

`llm-qwen` auto-wires the newest `strata-vision` binary when `mmproj-BF16.gguf` sits beside `--ple-gguf`:
- `gpu: false`, `elastic: true`, `elastic_idle_s: 60`, `threads: 4`, `max_tokens: 512`
- Adds `--vision` to `args`, `args_written`, and `args_derived` in `daily.rocm.json`
- VRAM overhead: 0 MiB always
- RAM overhead: ~914 MiB RSS only while active; unloads cleanly after 60 s idle
- Latency (measured): 3.0 s CPU cold start, 5.21 s total image turn (`res=1536`, port `6769`, `+10 MiB` VRAM noise, `916 MiB` RSS active, unloaded cleanly after 60 s idle); earlier `res=2048` run took 4.9 s cold start / 8.35 s total

For OpenCode (`~/.config/opencode/opencode.jsonc`), set `capabilities.input` to `["text", "image"]` and `baseURL` to `http://127.0.0.1:6769/v1`.

## Benchmarks

### KV cache & 12-task executable cognitive suite

Domains: System C/Rust, Concurrency C++/Rust, HFT lock-free SPSC and Rust LOB, pure-Python CRISP-DM and OLS, Codeforces C++ LIS count and halving Dijkstra, CRT and Kirchhoff/matrix-exp math (`temp=0.0`, `max_tokens=6144`, `reasoning_budget_tokens=2048`).

| Config | Score | Avg decode | Peak | Wall time |
| --- | ---: | ---: | ---: | ---: |
| `int8` (ROCm 10.2) | 9/12 | 95.5 tok/s | 100.0 tok/s | 322.7 s |
| `k8v4` (ROCm 10.2) | 10/12 | 100.8 tok/s | 111.4 tok/s | 274.8 s |

### VRAM reserve tradeoffs (`k8v4`, ROCm 10.2.0, `vm.swappiness=150`)

| Metric | `2048` MiB | `1536` MiB (current) | `1024` MiB |
| --- | ---: | ---: | ---: |
| GPU expert cache slots | 6,577 (6.03 GiB) | 7,119 (6.53 GiB) | 7,667 (7.03 GiB) |
| Pinned RAM experts | 4.66 GiB | 4.16 GiB | 3.66 GiB |
| Kernel free VRAM (idle / active desktop) | 1,809 / 1,472 MiB | ~974 MiB active | 785 MiB idle |

`1024` left too little margin once Hyprland + browser + `qs` + Spotify + kitty (~759 MiB) were open. `1536` keeps nearly 1 GiB free VRAM on an active desktop while giving +544 expert slots and +0.50 GiB more free RAM than `2048`.

### RAM keep & swappiness (desktop responsiveness)

- `--ram-keep-gib 4` beats `5`: `5` dropped pinned experts from `4.66 GiB` to `1.45 GiB`, spiked file-tier reads `8.2x` (`8,610 MB` to `70,819 MB`), and worsened tab latency (`2.8 ms` med / `11.7 ms` spike vs `2.1 ms`).
- `vm.swappiness = 150` beats `10` with `7.7 GiB` zram: at `4.2 GiB` desktop load it cut cold-warmup SSD reads from `1,458 MB` (`0.17x`) to `653 MB` (`0.07x`); at `6.0 GiB` desktop load it held tab-switch latency at `1.7 ms` vs `6.2 ms` (`3.6x` smoother).
