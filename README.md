# GGUF to Strata

**All-in-one script that turns Hugging Face/GGUF models into [Strata](https://github.com/Niko1221/Strata)-compatible packs, patches PLE metadata, defaults to BF16, and auto-installs dependencies on Arch/CachyOS, Debian/Ubuntu, and Fedora.**

Strata does **not** define a new model file format — it consumes standard **GGUF** files with specific internal metadata requirements. The official path is to run `tools/iq_pack.py` (usually with `--compat-bf16`) and, for PLE/engram tables, set `general.architecture = "strata-ple"` in the GGUF header.

`gguf2strata.sh` automates that workflow end-to-end:

1. Detects your Linux distribution and installs required system packages.
2. Clones Strata and `llama.cpp` (for `gguf-py`).
3. Creates an isolated Python virtual environment and installs dependencies.
4. Converts Hugging Face model directories to GGUF via `llama.cpp` (optional).
5. Runs `iq_pack.py` with `--compat-bf16` (default) or without it (fallback).
6. Optionally re-stamps a PLE GGUF header to `general.architecture = "strata-ple"`.
7. Optionally runs Qwen4 split, profile generation, or MTP packaging.

> **Note**
> This script automates the known *manual* packaging process. It does **not** guarantee compatibility for arbitrary models.
> Strata may perform strict checks on tensor layout, metadata, file size, or SHA-256 for known models.

---

## Features

- ✅ One-command packaging for Strata.
- ✅ Automatic dependency installation for **Arch/CachyOS**, **Debian/Ubuntu**, and **Fedora**.
- ✅ Clones Strata and `llama.cpp` into a local work directory.
- ✅ Creates an isolated Python `venv`.
- ✅ Converts Hugging Face models to GGUF via `llama.cpp`.
- ✅ Runs `iq_pack.py` with `--compat-bf16` by default (fallback: `--no-compat-bf16`).
- ✅ Re-stamps PLE GGUF headers to `strata-ple` (independently reimplemented, based on the public description in Strata issue #6013).
- ✅ Optional Qwen4 support (`qwen4_split_gguf.py`).
- ✅ Optional profile generation (`make_profile.py`).
- ✅ Optional MTP packaging (`qwen4_mtp_rt.py`).

---

## Requirements

- Linux (tested on CachyOS).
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

```bash
./gguf2strata.sh --model-path <path> --out <dir> [options]
```

### Basic examples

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
| `--model-path <path>` | **Required.** Directory of a Hugging Face model (`config.json`) or a `.gguf` file. |
| `--out <dir>` | **Required.** Output directory for the Strata pack. |
| `--workdir <dir>` | Working directory for cloned repositories and venv. Default: `./strata-work`. |
| `--compat-bf16` | **Default.** Pass `--compat-bf16` to `iq_pack.py`. Required for most models. |
| `--no-compat-bf16` | Disable `--compat-bf16` (fallback). |
| `--ple-restamp` | Re-stamp a PLE GGUF header to `general.architecture = "strata-ple"`. |
| `--qwen4` | Run `qwen4_split_gguf.py` before `iq_pack.py` (Qwen4 models). |
| `--profile` | Run `make_profile.py` after packaging. Requires `--trace`. |
| `--trace <file>` | Trace file for `make_profile.py`. |
| `--mtp` | Run `qwen4_mtp_rt.py` after packaging. Requires `--mtp-path`. |
| `--mtp-path <path>` | Path to the MTP block (GGUF or safetensors). |
| `--help`, `-h` | Show help. |

---

## How it works

### 1. System dependencies

The script detects the distribution via `/etc/os-release` and installs:

- **Arch/CachyOS**: `python`, `python-pip`, `git`, `cmake`, `ninja`, `base-devel`, and Python libraries.
- **Debian/Ubuntu**: `python3`, `python3-pip`, `python3-venv`, `git`, `cmake`, `ninja-build`, `build-essential`, and Python libraries.
- **Fedora**: `python3`, `python3-pip`, `python3-virtualenv`, `git`, `cmake`, `ninja-build`, `gcc`, `gcc-c++`, `make`, and Python libraries.

### 2. Repository setup

The script clones:

- [`Niko1221/Strata`](https://github.com/Niko1221/Strata) → `$WORKDIR/Strata`
- [`ggerganov/llama.cpp`](https://github.com/ggerganov/llama.cpp) → `$WORKDIR/llama.cpp` (for `gguf-py`)

### 3. Python virtual environment

Creates `$WORKDIR/.venv` and installs:

- `numpy`, `jinja2`, `regex`, `pyyaml`, `tqdm`, `requests`, `pillow`, `psutil`
- `safetensors`, `transformers`, `sentencepiece`, `protobuf`

### 4. Model conversion (if needed)

If `--model-path` is a directory, the script runs:

```bash
python llama.cpp/convert_hf_to_gguf.py <model-dir> \
  --outfile <workdir>/model-converted.gguf \
  --outtype f16
```

### 5. Packaging with `iq_pack.py`

Locates `iq_pack.py` in `Strata/tools/` or `Strata/terminal/tools/` and runs:

```bash
PYTHONPATH=llama.cpp/gguf-py python iq_pack.py \
  --gguf <input.gguf> \
  --out <pack-dir> \
  [--compat-bf16]
```

### 6. PLE header re-stamp (`--ple-restamp`)

Applies an inline Python routine (independently reimplemented, based on the public description in Strata issue #6013) that:

- Reads the GGUF header.
- Removes existing `general.architecture` and `split.*` metadata.
- Injects `general.architecture = "strata-ple"`.
- Preserves tensor data and alignment.

Output: `<out-dir>/ple-stamped.gguf`.

### 7. Optional steps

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
- **BF16 compatibility** is required for most models. Use `--compat-bf16` (default) unless you have a specific reason to disable it.
- **PLE re-stamp** is only for PLE/engram table GGUFs, not the main model GGUF.
- **SHA-256 / file-size checks** may cause failures for known models if the packed file differs from the expected one.
- **Qwen4 support** is partial and depends on the current state of `qwen4_split_gguf.py` in the Strata repository.
- The script assumes a **bash** environment with `sudo` available. Root-only environments may need manual package installation.

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `iq_pack.py` not found | Ensure Strata cloned correctly. Check `$WORKDIR/Strata/tools/` and `terminal/tools/`. |
| `ModuleNotFoundError: gguf` | Ensure `PYTHONPATH` includes `llama.cpp/gguf-py`. The script sets it automatically. |
| PLE model rejected | Run with `--ple-restamp` and use the generated `ple-stamped.gguf`. |
| `--compat-bf16` fails | Try `--no-compat-bf16` as fallback. |
| Package installation fails | Install dependencies manually for your distro. See “System dependencies” above. |

---

## References

- [Strata repository](https://github.com/Niko1221/Strata)
- [Strata UNSLOTH_Q4.md](https://github.com/Niko1221/Strata/blob/main/docs/UNSLOTH_Q4.md)
- [Strata UNSLOTH_Q6.md](https://github.com/Niko1221/Strata/blob/main/docs/UNSLOTH_Q6.md)
- [Strata issue #6013](https://github.com/Niko1221/Strata/issues) (PLE header re-stamp discussion)
- [llama.cpp GGUF conversion](https://github.com/ggerganov/llama.cpp)

---

## License

This project is licensed under the **MIT License** — see the [LICENSE](LICENSE) file for details.

### Third-party notices

- This script invokes [Strata](https://github.com/Niko1221/Strata) and [llama.cpp](https://github.com/ggerganov/llama.cpp) as external tools. Their licenses apply to those components.
- `llama.cpp` is distributed under the MIT License.
- The PLE header re-stamp logic was independently reimplemented based on the public description in Strata issue #6013.
