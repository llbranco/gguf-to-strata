# GGUF to Strata

**All-in-one script that turns Hugging Face/GGUF models into [Strata](https://github.com/Niko1221/Strata)-compatible packs, downloads models from the Hugging Face Hub, concatenates multi-part GGUF files, patches PLE metadata, and defaults to BF16.**

Strata does **not** define a new model file format — it consumes standard **GGUF** files with specific internal metadata requirements. The official path is to run `tools/iq_pack.py` (usually with `--compat-bf16`) and, for PLE/engram tables, set `general.architecture = "strata-ple"` in the GGUF header.

`gguf2strata.sh` automates that workflow end-to-end and can also guide you through it interactively:

1. Detects your Linux distribution and installs required system packages.
2. Clones Strata and `llama.cpp` (for `gguf-py`).
3. Creates an isolated Python virtual environment and installs dependencies, including **PyTorch** (CPU by default, CUDA optional).
4. **Downloads models from the Hugging Face Hub**, listing files, resuming incomplete downloads, and auto-suggesting companion files (`config.json`, `tokenizer*`, `*.index.json`) when `.safetensors` shards are selected.
5. **Concatenates multi-part GGUF files** (`-00001-of-000NN`, `.part1ofN`, `.gguf-split-a`), with a guard that refuses `.safetensors` (which are *source* shards, not runtime slices).
6. Converts Hugging Face model directories to GGUF via `llama.cpp` (optional).
7. Reads GGUF metadata (pure `struct`, no external parser) and **suggests the right pipeline** — including strict detection of `qwen4exp`/`q4_35b`.
8. Runs `iq_pack.py` with `--compat-bf16` (default) or without it (fallback).
9. Optionally re-stamps a PLE GGUF header to `general.architecture = "strata-ple"`.
10. Optionally runs Qwen4 split, profile generation, or MTP packaging.

> **Note**
> This script automates the known *manual* packaging process. It does **not** guarantee compatibility for arbitrary models.
> Strata may perform strict checks on tensor layout, metadata, file size, or SHA-256 for known models.
> The `iq_pack.py` step currently targets **Qwen4-family MoE architectures** (`qwen4exp`/`q4_35b`). Other MoE and dense models may convert to GGUF but will be rejected by the packer.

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

The wizard follows a task-oriented layout: it asks *what you want to do*, not *which tool to call*.

```text
╔══════════════════════════════════════════════════════════╗
║                   gguf2strata — Interactive              ║
║          What would you like to do today?                ║
╠══════════════════════════════════════════════════════════╣
║  [1] Package a model (full pipeline)                     ║
║  [2] Just fix a PLE GGUF                                 ║
║  [3] Just split a Qwen4 GGUF                             ║
║  [4] Generate a profile from a trace                     ║
║  [5] Advanced / individual steps                         ║
║  [6] Download a model from Hugging Face                  ║
║  [7] Concatenate multi-part GGUF files                   ║
║  [0] Exit                                                ║
╚══════════════════════════════════════════════════════════╝
```

### Automatic metadata detection

After you provide a `.gguf` path (or a Hugging Face directory with `config.json`), the wizard reads only the **header** of the file — using a pure `struct` parser, no `gguf-py` dependency — and pre-marks the relevant extra steps:

| Detected in the GGUF | Pre-selected suggestion |
|---|---|
| `general.architecture` is exactly `qwen4exp` or `q4_35b` | **Qwen4 split** |
| Tensors named `*ple*` or `*engram*` | **PLE re-stamp** |
| A dedicated MTP block is present (`blk.40.*`, `*mtp*`, `*nextn*`) | **MTP packaging** |

Suggestions are **never forced** — each one is shown with a short note next to the option, and you can always override it.

The Qwen4 detection is **strict** on purpose: `qwen35`, `qwen3`, `llama`, `mixtral`, and other architectures are **not** flagged, even though their names contain "qwen" or "mtp". If you enable the split manually for a non-Qwen4 model, the pipeline **skips it at runtime** with a clear warning and continues with the remaining options.

### Advanced submenu

For atomic operations, the **Advanced / individual steps** entry exposes each step in isolation — useful for re-running one piece without redoing the whole pipeline:

- Run `iq_pack.py` only
- Run PLE re-stamp only
- Run `qwen4_split_gguf.py` only (validates architecture before running)
- Run `make_profile.py` only
- Run `qwen4_mtp_rt.py` only
- Re-install system dependencies
- Re-clone Strata and `llama.cpp`

---

## Features

- ✅ One-command packaging for Strata (CLI) **or** guided wizard (no args).
- ✅ Automatic dependency installation for **Arch/CachyOS**, **Debian/Ubuntu**, and **Fedora**.
- ✅ Clones Strata and `llama.cpp` into a local work directory.
- ✅ Creates an isolated Python `venv` and installs **PyTorch** (CPU default, CUDA optional via `TORCH_CUDA=1`).
- ✅ **Downloads models from Hugging Face** with file listing, resume, and companion auto-suggest.
- ✅ **Concatenates multi-part GGUF** files with strict extension validation.
- ✅ Converts Hugging Face model directories to GGUF via `llama.cpp` (`bf16` default; `--convert-outtype` to override).
- ✅ Reads GGUF metadata with a pure `struct` parser — no `gguf-py` needed for detection.
- ✅ **Strict** Qwen4 detection: only `qwen4exp`/`q4_35b` are flagged; a runtime guard skips the split otherwise.
- ✅ Runs `iq_pack.py` with `--compat-bf16` by default (fallback: `--no-compat-bf16`).
- ✅ Re-stamps PLE GGUF headers to `strata-ple` (independently reimplemented, based on the public description in Strata issue #6013).
- ✅ Outputs follow a predictable naming scheme: `<basename>-gguf2strata.gguf` for GGUF files, `./packs/<basename>-gguf2strata/` for pack directories.
- ✅ Refuses to open the wizard when `stdin` is not a TTY; falls back to `--help`.

---

## Requirements

- Linux (tested on CachyOS/Arch, Debian/Ubuntu, Fedora).
- `sudo` privileges (for system package installation).
- `git`, `bash`, `curl`, `coreutils` (`numfmt`), and standard build tools (installed automatically).
- **Disk space**: at least 2× the model size (for conversion + packing). PyTorch adds ~250 MB (CPU) or ~2.5 GB (CUDA).
- Internet access to clone repositories, install packages, and reach `huggingface.co`.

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

**Download a model from Hugging Face:**

```bash
./gguf2strata.sh \
  --hf-download cloudyu/Mixtral_13Bx2_MOE_22B \
  --hf-dest ./downloads
```

**Concatenate a multi-part GGUF:**

```bash
./gguf2strata.sh \
  --concat ./downloads/model-Q4_K_M-00001-of-00003.gguf \
  --concat-out ./downloads/model-Q4_K_M.gguf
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

### Packaging

| Option | Description |
|--------|-------------|
| `--model-path <path>` | Directory of a Hugging Face model (`config.json`) or a `.gguf` file. |
| `--out <dir>` | Output directory for the Strata pack. |
| `--workdir <dir>` | Working directory for cloned repositories and venv. Default: `./strata-work`. |
| `--compat-bf16` | **Default.** Pass `--compat-bf16` to `iq_pack.py`. Required for most models. |
| `--no-compat-bf16` | Disable `--compat-bf16` (fallback). |
| `--ple-restamp` | Re-stamp a PLE GGUF header to `general.architecture = "strata-ple"`. |
| `--qwen4` | Run `qwen4_split_gguf.py` before `iq_pack.py`. Skipped automatically if `arch` is not `qwen4exp`/`q4_35b`. |
| `--profile` | Run `make_profile.py` after packaging. Requires `--trace`. |
| `--trace <file>` | Trace file for `make_profile.py`. |
| `--mtp` | Run `qwen4_mtp_rt.py` after packaging. Requires `--mtp-path`. |
| `--mtp-path <path>` | Path to the MTP block (GGUF or safetensors). |
| `--convert-outtype <t>` | Output type for `convert_hf_to_gguf.py` (default: `bf16`; alternatives: `f16`, `f32`, `q8_0`, etc.). |
| `--skip-deps` | Skip the automatic system-dependency installation step. |
| `--help`, `-h` | Show help. |

### Download

| Option | Description |
|--------|-------------|
| `--hf-download <repo>` | Repository in the form `user/model` (e.g. `cloudyu/Mixtral_13Bx2_MOE_22B`). |
| `--hf-revision <rev>` | Branch, tag, or commit. Default: `main`. |
| `--hf-dest <dir>` | Destination directory. Default: `./downloads`. |

### Concatenation

| Option | Description |
|--------|-------------|
| `--concat <first-part>` | Path to the **first** part of a multi-part GGUF. |
| `--concat-out <file>` | Output file path (defaults to a name derived from the first part). |

### Environment variables

| Variable | Description |
|----------|-------------|
| `WORKDIR` | Overrides the default work directory. |
| `TORCH_CUDA=1` | Install the CUDA build of PyTorch instead of the CPU build. |

---

## Hugging Face download

The wizard lists **all files** in the repository with sizes and offers three selection modes:

- **`[A]`** — Download everything.
- **`[S]`** — Download all `.safetensors` shards **plus** the companion files needed for HF → GGUF conversion.
- **[numbers]** — Space-separated indices for fine-grained control.

When you select `.safetensors` shards manually (without `[A]` or `[S]`), the wizard **detects missing companion files** and offers to add them automatically:

- `config.json`
- `model.safetensors.index.json` (and any other `*.index.json`)
- `tokenizer.model` / `tokenizer.json` / `tokenizer_config.json`
- `special_tokens_map.json`
- `generation_config.json`
- `vocab.json` / `merges.txt` (if present)

This means the HF → GGUF flow works end-to-end without you having to remember which files the converter needs.

Downloads are **resumable**: if a file exists with the correct size, it is skipped; if the size differs, it is re-downloaded.

---

## Concatenating multi-part GGUF files

Some models are distributed as **runtime slices** (a single GGUF split into fixed-size chunks). These **must** be concatenated with `cat` — no header per chunk, just bytes.

The script supports these naming patterns:

- `model-Q4_K_M-00001-of-00003.gguf`
- `model.Q4_K_M.gguf.part1of2`
- `model.Q4_K_M.gguf-split-a`

Point to the **first** part. The script detects the rest, lists them, and writes the merged file.

> **`.safetensors` is refused on purpose.**
> Safetensors shards are **Hugging Face source files**, not runtime slices. Each shard has its own header; concatenating them with `cat` produces a corrupt file that no loader can read. The script prints a clear message explaining this and points you to `[1] Package a model → [1] Hugging Face model directory` instead.

---

## How it works

### 1. System dependencies

The script detects the distribution via `/etc/os-release` and installs:

- **Arch/CachyOS**: `python`, `python-pip`, `git`, `cmake`, `ninja`, `base-devel`, `curl`, `coreutils`, and Python libraries.
- **Debian/Ubuntu**: `python3`, `python3-pip`, `python3-venv`, `git`, `cmake`, `ninja-build`, `build-essential`, `curl`, `coreutils`, and Python libraries.
- **Fedora**: `python3`, `python3-pip`, `python3-virtualenv`, `git`, `cmake`, `ninja-build`, `gcc`, `gcc-c++`, `make`, `curl`, `coreutils`, and Python libraries.

If core tools and Python libraries are already present, the step is skipped. `--skip-deps` disables it entirely.

### 2. Repository setup

The script clones:

- [`Niko1221/Strata`](https://github.com/Niko1221/Strata) → `$WORKDIR/Strata`
- [`ggerganov/llama.cpp`](https://github.com/ggerganov/llama.cpp) → `$WORKDIR/llama.cpp` (for `gguf-py` and `convert_hf_to_gguf.py`)

### 3. Python virtual environment

Creates `$WORKDIR/.venv` and installs:

- **PyTorch** — CPU build by default (~250 MB); `TORCH_CUDA=1` installs the CUDA build (~2.5 GB). Required by `convert_hf_to_gguf.py`.
- `numpy`, `jinja2`, `regex`, `pyyaml`, `tqdm`, `requests`, `pillow`, `psutil`
- `safetensors`, `transformers`, `sentencepiece`, `protobuf`

### 4. GGUF metadata detection

Before packaging, the wizard reads the GGUF **header only** (no full-file scan) with a pure `struct` parser:

- Parses `general.architecture`, `general.name`, and the tensor name table.
- Infers whether the model is **exactly** a Qwen4 variant (`qwen4exp`/`q4_35b`), contains a PLE/engram table, or ships an MTP block.
- Pre-marks the corresponding options in the next screen, always letting you override.

The Qwen4 heuristic is **strict**: it does not look for substrings like `"qwen"` — only the exact architecture strings the splitter supports. This avoids false positives for `qwen35`, `qwen3`, and other families.

### 5. Model conversion (if needed)

If the source is a Hugging Face directory, the script runs:

```bash
PYTHONPATH=llama.cpp/gguf-py \
python llama.cpp/convert_hf_to_gguf.py <model-dir> \
  --outfile <workdir>/converted.gguf \
  --outtype bf16
```

The converter understands sharded models via `model.safetensors.index.json`, so downloading a full repository with `[S]` is enough.

### 6. Packaging with `iq_pack.py`

Locates `iq_pack.py` in `Strata/tools/` or `Strata/terminal/tools/` and runs:

```bash
PYTHONPATH=llama.cpp/gguf-py python iq_pack.py \
  --gguf <input.gguf> \
  --out <pack-dir> \
  [--compat-bf16]
```

### 7. Runtime guard for Qwen4 split

If `--qwen4` was requested but the detected architecture is not `qwen4exp`/`q4_35b`, the pipeline prints:

```
WARN: Qwen4 split was enabled, but detected architecture is 'qwen35' — not qwen4exp/q4_35b.
WARN: Skipping Qwen4 split; continuing with the remaining selected options.
```

This ensures the rest of the pipeline (BF16, PLE re-stamp, MTP, profile) still runs.

### 8. PLE header re-stamp (`--ple-restamp`)

Applies an inline Python routine (independently reimplemented, based on the public description in Strata issue #6013) that:

- Reads the GGUF header.
- Removes existing `general.architecture` and `split.*` metadata.
- Injects `general.architecture = "strata-ple"`.
- Preserves tensor data and alignment.

Output: `<out-dir>/<basename>-gguf2strata.gguf`.

### 9. Optional steps

- `--profile --trace <file>`: runs `make_profile.py`.
- `--mtp --mtp-path <path>`: runs `qwen4_mtp_rt.py`.

---

## Output

| Step | Path |
|------|------|
| Main pack | `<out-dir>/pack/` |
| PLE re-stamped GGUF (if `--ple-restamp`) | `<out-dir>/<basename>-gguf2strata.gguf` |
| Profile (if `--profile`) | `<out-dir>/expert-profile.bin` |
| MTP pack (if `--mtp`) | `<out-dir>/rt/` |
| Converted HF → GGUF (intermediate) | `<workdir>/converted.gguf` |

The converted GGUF is **not deleted** if `iq_pack.py` later rejects the model — you can reuse it with llama.cpp, LM Studio, KoboldCpp, or text-generation-webui.

---

## Limitations & Caveats

- **Not a universal converter.** Strata may reject GGUFs whose tensor layout or metadata differ from expected.
- **Strata targets Qwen4-family MoE.** The `iq_pack.py` step expects `qwen4exp`/`q4_35b` and will reject models with `the model has no expert tensors` or similar. Dense models (e.g. Qwen3.8-27B) and other MoE families (Llama 3.2 MoE, Mixtral, GLM-4) can be downloaded and converted to GGUF, but **will not be packed by Strata** in the current state.
- **Metadata suggestions are heuristics.** They are based on architecture names and tensor-name patterns, not on a full semantic analysis. Always override when in doubt.
- **BF16 compatibility** is required for most models. Use `--compat-bf16` (default) unless you have a specific reason to disable it.
- **PLE re-stamp** is only for PLE/engram table GGUFs, not the main model GGUF.
- **SHA-256 / file-size checks** may cause failures for known models if the packed file differs from the expected one.
- **`.safetensors` shards are not multi-part GGUFs.** They cannot be concatenated. Use `[1] Package a model → [1] Hugging Face model directory` instead.
- The script assumes a **bash** environment with `sudo` available. Root-only environments may need manual package installation.
- The wizard requires an interactive terminal. When `stdin` is not a TTY, it refuses to start and points to `--help`.
- **Disk usage**: PyTorch adds ~250 MB (CPU) or ~2.5 GB (CUDA) to the venv. A 20 GB model requires ~40 GB of free space during conversion + packing.

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `iq_pack.py` not found | Ensure Strata cloned correctly. Check `$WORKDIR/Strata/tools/` and `terminal/tools/`. |
| `ModuleNotFoundError: gguf` | Ensure `PYTHONPATH` includes `llama.cpp/gguf-py`. The script sets it automatically in conversion and packing. |
| `ModuleNotFoundError: torch` | Run again; `setup_venv` installs PyTorch. If it fails, install manually: `pip install torch --index-url https://download.pytorch.org/whl/cpu`. |
| `the model has no expert tensors` | The model isn't a Qwen4-family MoE. Strata currently supports `qwen4exp`/`q4_35b` only. Use a compatible model, or use the converted GGUF with `llama.cpp` directly. |
| `this is 'X', not a qwen4exp file` | Same as above. The Qwen4 splitter is strict; the pipeline skips it automatically now. |
| PLE model rejected | Run with `--ple-restamp` and use the generated `<basename>-gguf2strata.gguf`. |
| `--compat-bf16` fails | Try `--no-compat-bf16` as fallback. |
| Wizard not starting | `stdin` is not a TTY. Use CLI mode or run from a terminal. |
| `Refusing to concatenate .safetensors` | This is expected. Safetensors shards are source files, not GGUF slices. Use `[1] Package a model → [1] Hugging Face model directory`. |
| `convert_hf_to_gguf.py` fails on sharded model | Ensure **all** files were downloaded (use `[S]` in the wizard, or `[A]`). Missing `config.json` or `model.safetensors.index.json` will break conversion. |
| Package installation fails | Install dependencies manually for your distro. See “System dependencies” above. |

---

## References

- [Strata repository](https://github.com/Niko1221/Strata)
- [Strata UNSLOTH_Q4.md](https://github.com/Niko1221/Strata/blob/main/docs/UNSLOTH_Q4.md)
- [Strata UNSLOTH_Q6.md](https://github.com/Niko1221/Strata/blob/main/docs/UNSLOTH_Q6.md)
- [Strata issue #6013](https://github.com/Niko1221/Strata/issues) (PLE header re-stamp discussion)
- [llama.cpp GGUF conversion](https://github.com/ggerganov/llama.cpp)
- [Hugging Face Hub API](https://huggingface.co/docs/hub/api)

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
- PyTorch is distributed under the BSD-style license.
- The PLE header re-stamp logic was independently reimplemented based on the public description in Strata issue #6013.
