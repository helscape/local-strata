# local-strata

Launch presets and launchers for serving local models with [Strata](https://github.com/Niko1221/Strata) on this machine. Each model sits under its family and version, with its own config and launcher. Run `install.sh` to copy them onto a machine.

## Hardware this was tuned on

- CPU: Intel Core i5-12400F, 6 cores, 12 threads
- GPU: AMD Radeon RX 6700 XT (gfx1031), 12 GB VRAM
- RAM: 16 GB, 15.4 GiB reported by the kernel
- Swap: zram, 7.7 GiB
- Storage: T-FORCE 512 GB SATA SSD for the home directory and the model files
- OS: Arch Linux, CachyOS kernel
- Engine: Strata q4_lite 0.1.81, HIP build for gfx1031
- System ROCm: 10.2.0 (`/opt/rocm/lib`)

The budgets below assume roughly 11 GB of VRAM and 11 GB of RAM for the engine, leaving room for the desktop.

## Repository layout

```
local-strata/
  install.sh
  README.md
  qwen/
    qwen4/
      llm-qwen
      strata-rocm
      daily.json
```

Family first, then version. Each version directory holds the launcher and the config. Add a family by creating a directory at the root, then a version under it.

## Root cause of long-session RAM exhaustion

The official `0.1.81-linux-x86_64-hip-rx6000` engine bundles ROCm 7.13's `libamdhip64.so.7`, which leaks ~50 B of host heap per `hipGraphLaunch` inside `Verifier::run` (`Niko1221/Strata#10165`). Under hours of coding traffic this pushes `[heap]` up by several GiB, starves the Linux page cache for the non-resident expert file tier, and triggers disk read amplification (up to 8x in `daily.engine.log`), major page-fault stalls (up to 64 s), and decode collapse from ~80 tok/s to ~20 tok/s.

Strata's server (`serve/server_parts/http_api.py:with_component_engine`) prepends the bundled ROCm 7.13 folder to `LD_LIBRARY_PATH` whenever `exe` starts with `component:`. Setting `exe` to `strata-rocm` (an absolute path) bypasses that prepend and loads the installed system ROCm 10.2.0 libraries cleanly without modifying Strata's signed engine files.

Measured A/B on the same `strata` `0.1.81` binary, model, prompts, and 2,560 generated tokens (10 turns x 256 tokens):

| Metric | Bundled ROCm 7.13 | System ROCm 10.2.0 |
| --- | ---: | ---: |
| `[heap]` growth (10 turns) | +106.79 MiB | +0.02 MiB |
| `[heap]` growth per token | +42.71 KiB/tok | +0.01 KiB/tok |
| `RssAnon` growth (10 turns) | +112.64 MiB | +0.02 MiB |
| Post-145K 10-turn `[heap]` growth | not run | +0.00 MiB |
| Final `llm-qwen` run (10 turns) | not run | +1.48 MiB (+0.59 KiB/tok, 80.5 tok/s) |
| Median decode speed | 67.4 tok/s | 78.8 tok/s |
| Errors | 0 | 0 |

## The Qwen4 config

`qwen/qwen4/daily.json` serves the Strata model `qwen4-35b-a3b` at quantization `GSQ-RCO-IQ2_S` on port 8080.

The `extra` block carries the tuning:

- `--kv-grow`: elastic key/value memory, allocated as the conversation grows. This frees VRAM for a larger expert cache, which keeps the prompt path's experts in RAM.
- `--ram-keep-gib 4`: keeps 4 GiB of RAM free and holds the hottest experts in a page-locked RAM copy.
- `--vram-reserve-mib 1024`: reserves 1 GiB of VRAM for the desktop (~785 MiB free after Hyprland + compositor). Moves 1,090 more experts to VRAM (7,667 vs 6,577 slots) and drops pinned RAM experts from 4.66 GiB to 3.66 GiB (+1.00 GiB more free system RAM). Raise back to 1536 or 2048 before launching Unity, games, or heavy multi-tab GPU video decode.
- `--conversation-cache-mib 0`: turns off conversation parking, which removes the SSD spill and the RAM it consumes. This suits a single interactive session.
- `HSA_DISABLE_COREDUMP_ON_EXCEPTION=1`: stops a GPU exception from forking a coredump helper that can deliver SIGPIPE to the engine.
- `STRATA_ADAPT_OVERLAP_RESIDENT=1`: lets the adaptive expert swap overlap run during resident RAM mode.
- `STRATA_KV_HOST_REGISTER=1`: registers the key/value host memory so Linux stops migrating it, which cuts the GPU pauses that otherwise stall a verify window.

### KV cache, RAM headroom, and desktop tuning

`daily.json` uses `"kv": "k8v4"` (INT8 keys + rotated Q4_0 values: 2.25 GiB vs 2.84 GiB at 262K, 6,577 vs 6,534 initial expert slots, 21% to 25% fewer file-tier expert reads at 68K to 96K context).

Measured across a 12-task executable suite (System C/Rust, Concurrency C++/Rust, HFT lock-free SPSC and Rust LOB, pure-Python CRISP-DM and OLS, Codeforces C++ LIS count and halving Dijkstra, CRT and Kirchhoff/matrix-exp math):

| Config | Score | Avg decode | Peak | Wall time |
| --- | ---: | ---: | ---: | ---: |
| `int8` (ROCm 10.2) | 9/12 | 95.5 tok/s | 100.0 tok/s | 322.7 s |
| `k8v4` (ROCm 10.2) | 10/12 | 100.8 tok/s | 111.4 tok/s | 274.8 s |

VRAM reserve A/B (`k8v4`, ROCm 10.2.0, `vm.swappiness=150`, 1 run per side):

| Metric | `--vram-reserve-mib 2048` | `--vram-reserve-mib 1024` |
| --- | ---: | ---: |
| GPU expert cache slots | 6,577 (6.03 GiB) | 7,667 (7.03 GiB) |
| Pinned RAM experts | 4.66 GiB | 3.66 GiB |
| `MemAvailable` (idle / 98K) | 7,127 / 6,712 MiB | 8,227 / 7,711 MiB |
| Free VRAM (kernel, 98K) | 1,809 MiB | 785 MiB |
| 5x256 decode med / hit | 92.6 tok/s / 98.9% | 92.5 tok/s / 99.3% |
| Ramp prefill avg (24K–98K) | 834.4 tok/s | 840.8 tok/s |
| Ramp decode avg (24K–98K) | 69.0 tok/s | 82.3 tok/s |
| Ramp faults / wait / pause | 26 / 308 ms / 248 ms | 6 / 99 ms / 0 ms |

Desktop-usage measurements on this machine:

- `--ram-keep-gib 4` beats `5`: raising it to `5` shrank pinned resident experts from `4.66 GiB` to `1.45 GiB`, increased file-tier expert reads `8.2x` (`8,610 MB` to `70,819 MB`), and worsened simulated desktop tab latency (`2.8 ms` median, `11.7 ms` spike vs `2.1 ms`).
- `vm.swappiness = 150` beats `10` with `7.7 GiB` zram: at `4.2 GiB` desktop load it cut cold-warmup SSD reads from `1,458 MB` (`0.17x`) to `653 MB` (`0.07x`); at `6.0 GiB` desktop load it held tab-switch latency at `1.7 ms` vs `6.2 ms` (`3.6x` smoother) with `0 MiB` swap on the test workload and `31 MiB` compressed zram. Set in `/etc/sysctl.d/99-swappiness.conf`.
- `STRATA_KV_GROW_HOLD=1` and `STRATA_KV_GROW_FLOOR=65536` do not stop short side requests (such as 26-token title calls) from overwriting the single live prompt cache when `--conversation-cache-mib 0` (`reused=0`). Avoid routing tiny side requests to the same server.

## Install

Run the installer at the repository root:

```bash
./install.sh
```

It lists every model in the repository, lets you pick one or several, asks for each model's directory, then copies the config into `~/.config/strata/launch-presets/` and the launchers (`llm-qwen`, `strata-rocm`) into `~/.local/bin/`. Strata must already be installed.

## Launch

Start, check, or stop the model with `llm-qwen`:

```bash
llm-qwen
llm-qwen status
llm-qwen stop
```

If `/opt/rocm/lib/libamdhip64.so.7` is absent, `llm-qwen` falls back to `strata launch --preset daily --no-tui --yes`.

Confirm it is loaded:

```bash
curl -s http://127.0.0.1:8080/health
```

Wait for `"loaded": true`.

## Adding another model

Create a family and version directory, put a config and a launcher inside, then run `install.sh` again. Give each config a unique `name` so its preset does not clash with an existing one.
