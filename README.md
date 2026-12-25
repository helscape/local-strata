# local-strata

Launch presets and launcher scripts for serving local models with [Strata](https://github.com/Niko1221/Strata). Each model lives under `<family>/<version>/` with its own preset config, launcher, and notes (`README.md`) covering model-specific tuning, benchmarks, and quirks.

## Prerequisites

- [Strata](https://github.com/Niko1221/Strata) installed (`~/.local/bin/strata` or on `PATH`).
- Downloaded model files and prepared Strata pack for the model you want to run.
- `python3` (used by `install.sh` and launchers to update JSON configs).
- Optional on AMD Linux: system ROCm installed under `/opt/rocm/lib` so launchers can bypass older bundled ROCm libraries.

## Repository layout

```text
local-strata/
  install.sh
  README.md
  qwen/
    qwen4/
      README.md      # tuning, benchmarks, and quirks for Qwen4-35B-A3B
      daily.json
      llm-qwen
      strata-rocm
```

`install.sh` skips `*.json` (copies presets instead) and `README*` when installing launchers, so documentation stays beside each model cleanly.

## Install

```bash
./install.sh
```

The installer lists every `<family>/<version>` directory containing a preset JSON, asks which models to install and where their model files live, then copies:

- Preset JSON files to `~/.config/strata/launch-presets/`
- Executable launcher scripts to `~/.local/bin/`

## Host tuning (Linux desktop)

Two host-level settings help keep long sessions responsive on a 16 GB RAM desktop with zram and an AMD GPU:

- **zram swappiness** (`/etc/sysctl.d/99-swappiness.conf`): `vm.swappiness = 150`
- **THP compaction guard** (`/etc/tmpfiles.d/99-thp.conf`):

  ```text
  w /sys/kernel/mm/transparent_hugepage/enabled - - - - madvise
  w /sys/kernel/mm/transparent_hugepage/defrag - - - - never
  w /sys/kernel/mm/transparent_hugepage/khugepaged/defrag - - - - 0
  ```

  Apply without rebooting via `sudo systemd-tmpfiles --create /etc/tmpfiles.d/99-thp.conf`.

See each model's `README.md` for measured impact and model-specific overrides.

## Launch

Each model directory provides its own launcher. For Qwen4:

```bash
llm-qwen
llm-qwen status
llm-qwen stop
```

Verify the server is loaded (default port in `qwen/qwen4/daily.json` is `6769`):

```bash
curl -s http://127.0.0.1:6769/health
```

Wait for `"loaded": true`.

## Models

- [qwen/qwen4](qwen/qwen4/README.md): Qwen4-35B-A3B (`GSQ-RCO-IQ2_S`) on RX 6700 XT 12 GB + 16 GB RAM, port `6769`, ROCm 10.2 wrapper, THP pause fix, and CPU elastic vision.

## Adding another model

Create `<family>/<version>/` with a uniquely named preset JSON, a launcher script, and a `README.md` for its benchmarks and quirks, then re-run `./install.sh`.
