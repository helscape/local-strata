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

The budgets below assume roughly 11 GB of VRAM and 11 GB of RAM for the engine, leaving room for the desktop.

## Repository layout

```
local-strata/
  install.sh
  README.md
  qwen/
    qwen4/
      llm-qwen
      daily.json
```

Family first, then version. Each version directory holds the launcher and the config. Add a family by creating a directory at the root, then a version under it.

## The Qwen4 config

`qwen/qwen4/daily.json` serves the Strata model `qwen4-35b-a3b` at quantization `GSQ-RCO-IQ2_S` on port 8080. The launcher `llm-qwen` runs `strata launch --preset daily`.

The `extra` block carries the tuning:

- `--kv-grow`: elastic key/value memory, allocated as the conversation grows. This frees VRAM for a larger expert cache, which keeps the prompt path's experts in RAM.
- `--ram-keep-gib 4`: keeps 4 GiB of RAM free and holds the hottest experts in a page-locked RAM copy.
- `--vram-reserve-mib 2048`: reserves 2 GiB of VRAM for the desktop.
- `--conversation-cache-mib 0`: turns off conversation parking, which removes the SSD spill and the RAM it consumes. This suits a single interactive session.
- `HSA_DISABLE_COREDUMP_ON_EXCEPTION=1`: stops a GPU exception from forking a coredump helper that can deliver SIGPIPE to the engine.
- `STRATA_ADAPT_OVERLAP_RESIDENT=1`: lets the adaptive expert swap overlap run during resident RAM mode.
- `STRATA_KV_HOST_REGISTER=1`: registers the key/value host memory so Linux stops migrating it, which cuts the GPU pauses that otherwise stall a verify window.

Measured on this machine: sustained decode of 76 to 85 tokens per second on 50K to 70K token prompts, cold prefill near 660 tokens per second, engine RSS about 8.5 GiB with no swap, and no verify-timeout crashes.

## Install

Run the installer at the repository root:

```bash
./install.sh
```

It lists every model in the repository, lets you pick one or several, asks for each model's directory, then copies the config into `~/.config/strata/launch-presets/` and the launcher into `~/.local/bin/`. Strata must already be installed.

The model directory is the folder holding the Strata shards for that model. The installer writes it into the config's `model_path`, so no local path is stored in the repository.

## Launch

After installing, start a model with its launcher:

```bash
llm-qwen
```

Confirm it is loaded:

```bash
curl -s http://127.0.0.1:8080/health
```

Wait for `"loaded": true`.

## Adding another model

Create a family and version directory, put a config and a launcher inside, then run `install.sh` again. Give each config a unique `name` so its preset does not clash with an existing one.
