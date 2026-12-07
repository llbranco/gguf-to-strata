# GGUF to Strata

**All-in-one script that turns Hugging Face/GGUF models into [Strata](https://github.com/Niko1221/Strata)-compatible packs, patches PLE metadata, defaults to BF16, and auto-installs dependencies on Arch/CachyOS, Debian/Ubuntu, and Fedora.**

Strata does **not** define a new model file format — it consumes standard **GGUF** files with specific internal metadata requirements. The official path is to run `tools/iq_pack.py` (usually with `--compat-bf16`) and, for PLE/engram tables, set `general.architecture = "strata-ple"` in the GGUF header.

`gguf2strata.sh` automates that workflow end-to-end and can also guide you through it interactively:

1. Detects your Linux distribution and installs required system packages.
2. Clones Strata and `llama.cpp` (for `gguf-py`).
3. Creates an isolated Python virtual environment and installs dependencies.
4. Converts Hugging Face model directories to GGUF via `llama.cpp` (optional).
5. Reads GGUF metadata (pure `struct`, no external parser) and suggests the right pipeline.
6. Runs `iq_pack.py` with `--compat-bf16` (default) or without it (fallback).
7. Optionally re-stamps a PLE GGUF header to `general.architecture = "strata-ple"`.
8. Optionally runs Qwen4 split, profile generation, or MTP packaging.

> **Note**
> This script automates the known *manual* packaging process. It does **not** guarantee compatibility for arbitrary models.
> Strata may perform strict checks on tensor layout, metadata, file size, or SHA-256 for known models.

---

## Two ways to run it

### 1. Interactive wizard (no arguments)

```bash
./gguf2strata.sh
```

Opens a task-oriented menu. Each entry leads to a short guided flow, and after every task the wizard returns to the main menu so you can chain tasks.

### 2. CLI mode (flags)

```bash
./gguf2strata.sh --model-path <path> --out <dir> [options]
```

Any flag bypasses the wizard, preserving automation and scripting. Use `--help` for the full list of options.

> If `stdin` is **not** a TTY (e.g. called from a pipe or CI), the wizard is disabled and the script prints a short usage message pointing to `--help`.

---

## Interactive wizard overview

The wizard follows a task-oriented layout (**Approach C**): it asks *what you want to do*, not *which tool to call*.

```text
╔══════════════════════════════════════════════════════════╗
║                    gguf2strata v1.0                      ║
║          What would you like to do today?                ║
╠══════════════════════════════════════════════════════════╣
║  [1] Package a model (full pipeline)                     ║
║  [2] Just fix a PLE GGUF                                 ║
║  [3] Just split a Qwen4 GGUF                             ║
║  [4] Generate a profile from a trace                     ║
║  [5] Advanced / individual steps                         ║
║  [0] Exit                                                ║
╚══════════════════════════════════════════════════════════╝
```

### Automatic metadata detection

After you provide a `.gguf` path (or a Hugging Face directory with `config.json`), the wizard reads only the **header** of the file — using a pure `struct` parser, no `gguf-py` dependency — and pre-marks the relevant extra steps:

| Detected in the GGUF | Pre-selected suggestion |
|---|---|
| `general.architecture` matches `qwen4*`, or tensors `blk.40.*` / `mtp` / `nextn` exist | **Qwen4 split** |
| Tensors named `*ple*` or `*engram*` | **PLE re-stamp** |
| A dedicated MTP block is present | **MTP packaging** |

Suggestions are **never forced** — each one is shown with a short note next to the option, and you can always override it.

```text
Step 3/4 — Extra steps (all optional)
  BF16 compatibility (recommended)  [Y/n]: Y
  PLE header re-stamp               [y/N]: N   (not suggested)
  Qwen4 split before packing        [Y/n]: Y   (suggested: Qwen4 architecture detected)
  Generate expert profile after     [y/N]: N
  Package MTP block after           [y/N]: N   (MTP block found)
```

### Advanced submenu

For atomic operations, the **Advanced / individual steps** entry exposes each step in isolation — useful for re-running one piece without redoing the whole pipeline.

---

## Features

- ✅ One-command packaging for Strata (CLI) **or** guided wizard (no args).
- ✅ Automatic dependency installation for **Arch/CachyOS**, **Debian/Ubuntu**, and **Fedora**.
- ✅ Clones Strata and `llama.cpp` into a local work directory.
- ✅ Creates an isolated Python `venv`.
- ✅ Converts Hugging Face models to GGUF via `llama.cpp`.
- ✅ Reads GGUF metadata with a pure `struct` parser — no `gguf-py` needed for detection.
- ✅ **Suggests** pipeline steps based on detected architecture/tensors, but always lets the user override.
- ✅ Runs `iq_pack.py` with `--compat-bf16` by default (fallback: `--no-compat-bf16`).
- ✅ Re-stamps PLE GGUF headers to `strata-ple` (independently reimplemented, based on the public description in Strata issue #6013).
- ✅ Optional Qwen4 support (`qwen4_split_gguf.py`).
- ✅ Optional profile generation (`make_profile.py`).
- ✅ Optional MTP packaging (`qwen4_mtp_rt.py`).
- ✅ Refuses to open the wizard when `stdin` is not a TTY; falls back to `--help`.

---

## Requirements

- Linux (tested on CachyOS/Arch, Debian/Ubuntu, Fedora).
- `sudo` privileges (for system package installation).
- `git`, `bash`, and standard build tools (installed automatically).
- Internet access to clone repositories and install packages.

---

## Installation

```bash
git clone https://github.com/<your-user>/gguf2strata.git
cd gguf2strata
chmod +x gguf2strata.sh
```

No additional setup is required — the script installs dependencies on first run.

---

## Usage

### Interactive (recommended for first-time users)

```bash
./gguf2strata.sh
```

### CLI

```bash
./gguf2strata.sh --model-path <path> --out <dir> [options]
```

#### Examples

**Package an existing GGUF (e.g. Unsloth UD-Q4_K_XL) with BF16 compatibility:**

```bash
./gguf2strata.sh \
  --model-path ./Qwen3.8-Flash-Next-UD-Q4_K_XL.gguf \
  --out ./packs/qwen38-ud-q4
```

**Convert a Hugging Face model to GGUF and package it:**

```bash
./gguf2strata.sh \
  --model-path ./Qwen4-35B-A3B \
  --out ./packs/qwen4 \
  --qwen4
```

**Re-stamp a PLE table GGUF:**

```bash
./gguf2strata.sh \
  --model-path ./engram-Q8_0.gguf \
  --out ./packs/engram \
  --ple-restamp
```

**Fallback: disable `--compat-bf16`**

```bash
./gguf2strata.sh \
  --model-path ./model.gguf \
  --out ./packs/model \
  --no-compat-bf16
```

---

## Options

| Option | Description |
|--------|-------------|
| `--model-path <path>` | **Required in CLI mode.** Directory of a Hugging Face model (`config.json`) or a `.gguf` file. |
| `--out <dir>` | **Required in CLI mode.** Output directory for the Strata pack. |
| `--workdir <dir>` | Working directory for cloned repositories and venv. Default: `./strata-work`. |
| `--compat-bf16` | **Default.** Pass `--compat-bf16` to `iq_pack.py`. Required for most models. |
| `--no-compat-bf16` | Disable `--compat-bf16` (fallback). |
| `--ple-restamp` | Re-stamp a PLE GGUF header to `general.architecture = "strata-ple"`. |
| `--qwen4` | Run `qwen4_split_gguf.py` before `iq_pack.py` (Qwen4 models). |
| `--profile` | Run `make_profile.py` after packaging. Requires `--trace`. |
| `--trace <file>` | Trace file for `make_profile.py`. |
| `--mtp` | Run `qwen4_mtp_rt.py` after packaging. Requires `--mtp-path`. |
| `--mtp-path <path>` | Path to the MTP block (GGUF or safetensors). |
| `--skip-deps` | Skip the automatic system-dependency installation step. |
| `--help`, `-h` | Show help. |

---

## How it works

### 1. System dependencies

The script detects the distribution via `/etc/os-release` and installs:

- **Arch/CachyOS**: `python`, `python-pip`, `git`, `cmake`, `ninja`, `base-devel`, and Python libraries.
- **Debian/Ubuntu**: `python3`, `python3-pip`, `python3-venv`, `git`, `cmake`, `ninja-build`, `build-essential`, and Python libraries.
- **Fedora**: `python3`, `python3-pip`, `python3-virtualenv`, `git`, `cmake`, `ninja-build`, `gcc`, `gcc-c++`, `make`, and Python libraries.

If core tools and Python libraries are already present, the step is skipped. `--skip-deps` disables it entirely.

### 2. Repository setup

The script clones:

- [`Niko1221/Strata`](https://github.com/Niko1221/Strata) → `$WORKDIR/Strata`
- [`ggerganov/llama.cpp`](https://github.com/ggerganov/llama.cpp) → `$WORKDIR/llama.cpp` (for `gguf-py`)

### 3. Python virtual environment

Creates `$WORKDIR/.venv` and installs:

- `numpy`, `jinja2`, `regex`, `pyyaml`, `tqdm`, `requests`, `pillow`, `psutil`
- `safetensors`, `transformers`, `sentencepiece`, `protobuf`

### 4. GGUF metadata detection

Before packaging, the wizard reads the GGUF **header only** (no full-file scan) with a pure `struct` parser:

- Parses `general.architecture`, `general.name`, and the tensor name table.
- Infers whether the model looks like a Qwen4 variant, contains a PLE/engram table, or ships an MTP block.
- Pre-marks the corresponding options in the next screen, always letting you override.

### 5. Model conversion (if needed)

If the source is a Hugging Face directory, the script runs:

```bash
python llama.cpp/convert_hf_to_gguf.py <model-dir> \
  --outfile <workdir>/converted.gguf \
  --outtype f16
```

### 6. Packaging with `iq_pack.py`

Locates `iq_pack.py` in `Strata/tools/` or `Strata/terminal/tools/` and runs:

```bash
PYTHONPATH=llama.cpp/gguf-py python iq_pack.py \
  --gguf <input.gguf> \
  --out <pack-dir> \
  [--compat-bf16]
```

### 7. PLE header re-stamp (`--ple-restamp`)

Applies an inline Python routine (independently reimplemented, based on the public description in Strata issue #6013) that:

- Reads the GGUF header.
- Removes existing `general.architecture` and `split.*` metadata.
- Injects `general.architecture = "strata-ple"`.
- Preserves tensor data and alignment.

Output: `<out-dir>/ple-stamped.gguf`.

### 8. Optional steps

- `--qwen4`: runs `qwen4_split_gguf.py` before `iq_pack.py`.
- `--profile --trace <file>`: runs `make_profile.py`.
- `--mtp --mtp-path <path>`: runs `qwen4_mtp_rt.py`.

---

## Output

- Main pack: `<out-dir>/pack/`
- PLE re-stamped GGUF (if `--ple-restamp`): `<out-dir>/ple-stamped.gguf`
- Profile (if `--profile`): `<out-dir>/expert-profile.bin`
- MTP pack (if `--mtp`): `<out-dir>/rt/`

---

## Limitations & Caveats

- **Not a universal converter.** Strata may reject GGUFs whose tensor layout or metadata differ from expected.
- **Metadata suggestions are heuristics.** They are based on architecture names and tensor-name patterns, not on a full semantic analysis. Always override when in doubt.
- **BF16 compatibility** is required for most models. Use `--compat-bf16` (default) unless you have a specific reason to disable it.
- **PLE re-stamp** is only for PLE/engram table GGUFs, not the main model GGUF.
- **SHA-256 / file-size checks** may cause failures for known models if the packed file differs from the expected one.
- **Qwen4 support** is partial and depends on the current state of `qwen4_split_gguf.py` in the Strata repository.
- The script assumes a **bash** environment with `sudo` available. Root-only environments may need manual package installation.
- The wizard requires an interactive terminal. When `stdin` is not a TTY, it refuses to start and points to `--help`.

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `iq_pack.py` not found | Ensure Strata cloned correctly. Check `$WORKDIR/Strata/tools/` and `terminal/tools/`. |
| `ModuleNotFoundError: gguf` | Ensure `PYTHONPATH` includes `llama.cpp/gguf-py`. The script sets it automatically. |
| PLE model rejected | Run with `--ple-restamp` and use the generated `ple-stamped.gguf`. |
| `--compat-bf16` fails | Try `--no-compat-bf16` as fallback. |
| Wizard not starting | `stdin` is not a TTY. Use CLI mode or run from a terminal. |
| Package installation fails | Install dependencies manually for your distro. See “System dependencies” above. |

---

## References

- [Strata repository](https://github.com/Niko1221/Strata)
- [Strata UNSLOTH_Q4.md](https://github.com/Niko1221/Strata/blob/main/docs/UNSLOTH_Q4.md)
- [Strata UNSLOTH_Q6.md](https://github.com/Niko1221/Strata/blob/main/docs/UNSLOTH_Q6.md)
- [Strata issue #6013](https://github.com/Niko1221/Strata/issues) (PLE header re-stamp discussion)
- [llama.cpp GGUF conversion](https://github.com/ggerganov/llama.cpp)

---

## AI Assistance Disclosure

Parts of this project — including portions of the shell script, the inline Python helper routines (GGUF metadata reader and PLE header re-stamp), and this README — were drafted with the assistance of a **large language model (AI)**.

The human author:

- Reviewed, tested, and adapted every AI-generated block.
- Owns responsibility for the behavior, correctness, and security of the code.
- Considers the AI output as a starting point, not as authoritative.

If you find a bug, an incorrect assumption, or an unsafe pattern, **please open a GitHub issue** — AI assistance does not exempt the project from peer review.

The AI was **not** used to:
- Generate the license text (MIT).
- Reproduce code from Strata, llama.cpp, or any other project without attribution.

---

## License

This project is licensed under the **MIT License** — see the [LICENSE](LICENSE) file for details.

### Third-party notices

- This script invokes [Strata](https://github.com/Niko1221/Strata) and [llama.cpp](https://github.com/ggerganov/llama.cpp) as external tools. Their licenses apply to those components.
- `llama.cpp` is distributed under the MIT License.
- The PLE header re-stamp logic was independently reimplemented based on the public description in Strata issue #6013.
