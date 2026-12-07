#!/usr/bin/env bash
#
# gguf2strata.sh — Package models for Strata.
#
# Run with no arguments for an interactive wizard.
# Run with flags for CLI/automation mode.
#
set -euo pipefail

# ─────────────────────────────────────────────────────────────
# Globals
# ─────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKDIR="${WORKDIR:-$SCRIPT_DIR/strata-work}"

STRATA_DIR=""
LLAMA_DIR=""
VENV_DIR=""
PYTHON_BIN=""

COMPAT_BF16=1
PLE_RESTAMP=0
QWEN4=0
MAKE_PROFILE=0
TRACE_FILE=""
MTP=0
MTP_PATH=""
MODEL_PATH=""
OUT_DIR=""
SKIP_DEPS=0

HF_DOWNLOAD=0
HF_REPO=""
HF_REVISION="main"
HF_DEST="./downloads"

CONCAT=0
CONCAT_FIRST=""
CONCAT_OUT=""

GGUF_VERSION=""
GGUF_ARCH=""
GGUF_NAME=""
GGUF_TENSOR_COUNT=0
METADATA_OK=0
SUGGEST_QWEN4=0
SUGGEST_PLE=0
SUGGEST_MTP=0

# ─────────────────────────────────────────────────────────────
# Colors and logging
# ─────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
    C_GREEN=$'\033[0;32m'; C_YELLOW=$'\033[0;33m'; C_RED=$'\033[0;31m'
    C_BLUE=$'\033[0;34m';  C_BOLD=$'\033[1m'; C_NC=$'\033[0m'
else
    C_GREEN=""; C_YELLOW=""; C_RED=""; C_BLUE=""; C_BOLD=""; C_NC=""
fi

log()  { echo "${C_GREEN}[gguf2strata]${C_NC} $*"; }
info() { echo "${C_BLUE}[gguf2strata]${C_NC} $*"; }
warn() { echo "${C_YELLOW}[gguf2strata] WARN:${C_NC} $*" >&2; }
err()  { echo "${C_RED}[gguf2strata] ERROR:${C_NC} $*" >&2; }

# ─────────────────────────────────────────────────────────────
# Naming helpers
# ─────────────────────────────────────────────────────────────
gguf2strata_filename() {
    local src="$1"
    local base
    base="$(basename "$src")"
    base="${base%.gguf}"
    base="${base// /_}"
    echo "${base}-gguf2strata.gguf"
}

gguf2strata_dirname() {
    local src="$1"
    local base
    base="$(basename "$src")"
    base="${base%.gguf}"
    base="${base// /_}"
    echo "./packs/${base}-gguf2strata"
}

# ─────────────────────────────────────────────────────────────
# Distro detection
# ─────────────────────────────────────────────────────────────
detect_distro() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        case "${ID:-}" in
            arch|cachyos|manjaro|endeavouros) echo "arch" ;;
            debian|ubuntu|linuxmint|pop|zorin) echo "debian" ;;
            fedora|rhel|centos|rocky|alma) echo "fedora" ;;
            *) echo "unknown" ;;
        esac
    else
        echo "unknown"
    fi
}

# ─────────────────────────────────────────────────────────────
# System dependencies
# ─────────────────────────────────────────────────────────────
install_system_deps() {
    if [[ "$SKIP_DEPS" -eq 1 ]]; then
        log "Skipping system dependencies (SKIP_DEPS=1)."
        return 0
    fi

    local need=0
    for t in python3 pip3 git cmake ninja curl numfmt; do
        command -v "$t" >/dev/null 2>&1 || need=1
    done
    if [[ "$need" -eq 0 ]] \
       && python3 -c "import numpy, jinja2, regex, yaml, tqdm" 2>/dev/null; then
        log "Core tools and Python libraries already present."
        return 0
    fi

    local distro
    distro=$(detect_distro)
    log "Detected distro: $distro"

    case "$distro" in
        arch)
            log "Installing packages via pacman..."
            sudo pacman -Sy --needed --noconfirm \
                python python-pip git cmake ninja base-devel curl coreutils \
                python-virtualenv python-numpy python-jinja python-regex \
                python-yaml python-tqdm python-requests python-pillow python-psutil
            ;;
        debian)
            log "Installing packages via apt..."
            sudo apt-get update
            sudo apt-get install -y \
                python3 python3-pip python3-venv git cmake ninja-build build-essential \
                curl coreutils \
                python3-numpy python3-jinja2 python3-regex python3-yaml \
                python3-tqdm python3-requests python3-pil python3-psutil
            ;;
        fedora)
            log "Installing packages via dnf..."
            sudo dnf install -y \
                python3 python3-pip python3-virtualenv git cmake ninja-build \
                gcc gcc-c++ make curl coreutils \
                python3-numpy python3-jinja2 python3-regex \
                python3-pyyaml python3-tqdm python3-requests python3-pillow python3-psutil
            ;;
        *)
            warn "Unknown distro. Install manually:"
            warn "  Tools:  python3, pip, git, cmake, ninja, curl, coreutils, C++ compiler"
            warn "  Python: numpy, jinja2, regex, pyyaml, tqdm, requests, pillow, psutil"
            ;;
    esac
}

# ─────────────────────────────────────────────────────────────
# Repository setup
# ─────────────────────────────────────────────────────────────
prepare_repos() {
    mkdir -p "$WORKDIR"
    STRATA_DIR="$WORKDIR/Strata"
    LLAMA_DIR="$WORKDIR/llama.cpp"

    if [[ ! -d "$STRATA_DIR/.git" ]]; then
        log "Cloning Strata into $STRATA_DIR..."
        git clone --depth 1 https://github.com/Niko1221/Strata.git "$STRATA_DIR"
    else
        log "Strata already present at $STRATA_DIR."
    fi

    if [[ ! -d "$LLAMA_DIR/.git" ]]; then
        log "Cloning llama.cpp into $LLAMA_DIR..."
        git clone --depth 1 https://github.com/ggerganov/llama.cpp.git "$LLAMA_DIR"
    else
        log "llama.cpp already present at $LLAMA_DIR."
    fi
}

# ─────────────────────────────────────────────────────────────
# Python virtual environment
# ─────────────────────────────────────────────────────────────
setup_venv() {
    VENV_DIR="$WORKDIR/.venv"
    if [[ ! -d "$VENV_DIR" ]]; then
        log "Creating Python virtual environment at $VENV_DIR..."
        python3 -m venv "$VENV_DIR"
    fi
    # shellcheck disable=SC1091
    source "$VENV_DIR/bin/activate"
    PYTHON_BIN="$VENV_DIR/bin/python"

    log "Installing Python packages in venv..."
    "$PYTHON_BIN" -m pip install --quiet --upgrade pip
    "$PYTHON_BIN" -m pip install --quiet \
        numpy jinja2 regex pyyaml tqdm requests pillow psutil \
        safetensors transformers sentencepiece protobuf
    log "Python environment ready."
}

ensure_env() {
    install_system_deps
    prepare_repos
    setup_venv
}

# ─────────────────────────────────────────────────────────────
# GGUF metadata reader (pure struct, strict Qwen4 detection)
# ─────────────────────────────────────────────────────────────
read_gguf_metadata() {
    local gguf="$1"
    python3 - "$gguf" <<'PYEOF'
import struct, sys

def read_all(path):
    with open(path, "rb") as f:
        header = f.read(24)
        if len(header) < 24 or header[:4] != b"GGUF":
            print("METADATA_ERROR=not_gguf")
            return
        ver, nt, nkv = struct.unpack("<IQQ", header[4:24])

        def read_string():
            (n,) = struct.unpack("<Q", f.read(8))
            return f.read(n).decode("utf-8", "replace")

        def skip_value(vtype):
            if vtype in (0, 1, 7):    f.seek(1, 1)
            elif vtype in (2, 3):     f.seek(2, 1)
            elif vtype in (4, 5, 6):  f.seek(4, 1)
            elif vtype == 8:
                (n,) = struct.unpack("<Q", f.read(8)); f.seek(n, 1)
            elif vtype == 9:
                (et,) = struct.unpack("<I", f.read(4))
                (cnt,) = struct.unpack("<Q", f.read(8))
                for _ in range(cnt):
                    skip_value(et)
            elif vtype in (10, 11, 12): f.seek(8, 1)

        def read_value(vtype):
            if vtype == 8:
                return read_string()
            if vtype == 4:  return struct.unpack("<I", f.read(4))[0]
            if vtype == 5:  return struct.unpack("<i", f.read(4))[0]
            if vtype == 10: return struct.unpack("<Q", f.read(8))[0]
            if vtype == 11: return struct.unpack("<q", f.read(8))[0]
            skip_value(vtype)
            return None

        WANTED = {"general.architecture", "general.name", "general.type"}
        meta = {}
        for _ in range(nkv):
            key = read_string()
            (vtype,) = struct.unpack("<I", f.read(4))
            if key in WANTED:
                meta[key] = read_value(vtype)
            else:
                skip_value(vtype)

        tensors = []
        for _ in range(nt):
            name = read_string()
            (n_dims,) = struct.unpack("<I", f.read(4))
            f.seek(n_dims * 8 + 4 + 8, 1)
            tensors.append(name)

        arch = str(meta.get("general.architecture", ""))
        name = str(meta.get("general.name", ""))

        # Only true Qwen4 architectures are supported by qwen4_split_gguf.py.
        is_qwen4 = arch in ("qwen4exp", "q4_35b")
        has_mtp  = any(t.startswith("blk.40.") or "mtp" in t.lower()
                       or "nextn" in t.lower() for t in tensors)
        has_ple  = any("ple" in t.lower() or "engram" in t.lower()
                       for t in tensors)

        print(f"METADATA_GGUF_VERSION={ver}")
        print(f"METADATA_ARCH={arch}")
        print(f"METADATA_NAME={name}")
        print(f"METADATA_TENSOR_COUNT={len(tensors)}")
        print(f"METADATA_SUGGEST_QWEN4={int(is_qwen4)}")
        print(f"METADATA_SUGGEST_PLE={int(has_ple)}")
        print(f"METADATA_SUGGEST_MTP={int(has_mtp)}")

try:
    read_all(sys.argv[1])
except Exception as e:
    print(f"METADATA_ERROR={str(e)[:200]}")
PYEOF
}

read_hf_metadata() {
    local hf_dir="$1"
    local config="$hf_dir/config.json"
    if [[ ! -f "$config" ]]; then
        echo "METADATA_ERROR=no_config_json"
        return
    fi
    python3 - "$config" <<'PYEOF'
import json, sys
try:
    with open(sys.argv[1]) as f:
        c = json.load(f)
except Exception as e:
    print(f"METADATA_ERROR={str(e)[:200]}")
    sys.exit(0)

model_type = c.get("model_type", "")
archs = c.get("architectures", [])
arch = model_type or (archs[0] if archs else "")
name = c.get("_name_or_path", "")
is_qwen4 = arch in ("qwen4exp", "q4_35b")
has_mtp  = "mtp" in str(c).lower()

print(f"METADATA_ARCH={arch}")
print(f"METADATA_NAME={name}")
print(f"METADATA_SUGGEST_QWEN4={int(is_qwen4)}")
print(f"METADATA_SUGGEST_PLE=0")
print(f"METADATA_SUGGEST_MTP={int(has_mtp)}")
PYEOF
}

parse_gguf_metadata() {
    local raw="$1"
    GGUF_VERSION=""; GGUF_ARCH=""; GGUF_NAME=""
    GGUF_TENSOR_COUNT=0; METADATA_OK=0
    SUGGEST_QWEN4=0; SUGGEST_PLE=0; SUGGEST_MTP=0

    while IFS='=' read -r k v; do
        case "$k" in
            METADATA_ERROR)         METADATA_OK=0 ;;
            METADATA_GGUF_VERSION)  GGUF_VERSION="$v"; METADATA_OK=1 ;;
            METADATA_ARCH)          GGUF_ARCH="$v"; METADATA_OK=1 ;;
            METADATA_NAME)          GGUF_NAME="$v" ;;
            METADATA_TENSOR_COUNT)  GGUF_TENSOR_COUNT="$v" ;;
            METADATA_SUGGEST_QWEN4) SUGGEST_QWEN4="$v" ;;
            METADATA_SUGGEST_PLE)   SUGGEST_PLE="$v" ;;
            METADATA_SUGGEST_MTP)   SUGGEST_MTP="$v" ;;
        esac
    done <<< "$raw"
}

# ─────────────────────────────────────────────────────────────
# PLE header re-stamp
# ─────────────────────────────────────────────────────────────
restamp_ple() {
    local input_gguf="$1"
    local output_gguf="$2"

    if [[ ! -f "$input_gguf" ]]; then
        err "Input file not found: $input_gguf"
        return 1
    fi

    log "Re-stamping PLE header: $input_gguf -> $output_gguf"
    cp "$input_gguf" "$output_gguf"

    python3 - "$output_gguf" <<'PYEOF'
import struct, sys
path = sys.argv[1]
f = open(path, "r+b")
h = f.read(1 << 20)
if h[:4] != b"GGUF":
    print("ERROR: not a GGUF file", file=sys.stderr)
    sys.exit(1)
ver, nt, nkv = struct.unpack("<IQQ", h[4:24])

def rds(p):
    return p + 8 + struct.unpack("<Q", h[p:p+8])[0]

ES = {0:1,1:1,2:2,3:2,4:4,5:4,6:4,7:1,10:8,11:8,12:8}

def skipv(p, t):
    if t == 8:
        return rds(p)
    if t == 9:
        et = struct.unpack("<I", h[p:p+4])[0]
        c = struct.unpack("<Q", h[p+4:p+12])[0]
        p += 12
        for _ in range(c):
            p = skipv(p, et)
        return p
    return p + ES[t]

p, keep, nkeep = 24, bytearray(), 0
for _ in range(nkv):
    s = struct.unpack("<Q", h[p:p+8])[0]
    k = h[p+8:p+8+s].decode("utf-8", "replace")
    st = p
    p = rds(p)
    t = struct.unpack("<I", h[p:p+4])[0]
    p += 4
    p = skipv(p, t)
    if k not in ("general.architecture", "strata.pad") and not k.startswith("split."):
        keep += h[st:p]
        nkeep += 1
kv_end = p
for _ in range(nt):
    p = rds(p)
    nd = struct.unpack("<I", h[p:p+4])[0]
    p += 4 + 8*nd + 4 + 8
ti_len = p - kv_end
ds = (p + 31) // 32 * 32

def gs(s):
    b = s.encode()
    return struct.pack("<Q", len(b)) + b

arch = gs("general.architecture") + struct.pack("<I", 8) + gs("strata-ple")
start = 24 + len(arch) + len(keep) + ti_len + 30
pad = ((ds - start) % 32 + 32) % 32
if start + pad > ds:
    print(f"ERROR: header does not fit alignment window "
          f"(start+pad={start+pad}, ds={ds})", file=sys.stderr)
    sys.exit(1)

new = h[:16] + struct.pack("<Q", nkeep + 2) + arch + bytes(keep) \
    + gs("strata.pad") + struct.pack("<I", 8) + gs("x" * pad) \
    + h[kv_end:kv_end+ti_len]
new += b"\x00" * (ds - len(new))
f.seek(0)
f.write(new)
f.close()
print(f"Re-stamp done: {path} (n_kv {nkv} -> {nkeep+2})")
PYEOF
    log "Re-stamp complete: $output_gguf"
}

# ─────────────────────────────────────────────────────────────
# HF -> GGUF conversion
# ─────────────────────────────────────────────────────────────
convert_hf_to_gguf() {
    local hf_dir="$1"
    local out_gguf="$2"
    local convert_script="$LLAMA_DIR/convert_hf_to_gguf.py"

    if [[ ! -f "$convert_script" ]]; then
        err "convert_hf_to_gguf.py not found at $convert_script"
        return 1
    fi

    log "Converting HF model to GGUF: $hf_dir -> $out_gguf"
    "$PYTHON_BIN" "$convert_script" "$hf_dir" --outfile "$out_gguf" --outtype f16
    log "Conversion complete: $out_gguf"
}

# ─────────────────────────────────────────────────────────────
# Hugging Face download (with companion-file auto-suggest)
# ─────────────────────────────────────────────────────────────
download_from_hf() {
    local repo="$1"
    local revision="${2:-main}"
    local dest_dir="${3:-.}"

    if [[ -z "$repo" ]]; then
        err "Repository is required (format: user/model)."
        return 1
    fi

    mkdir -p "$dest_dir"

    log "Fetching file list from $repo (revision: $revision)..."
    local api_url="https://huggingface.co/api/models/${repo}/tree/${revision}?recursive=1&expand=0"
    local json=""
    if ! json=$(curl -sL "$api_url"); then
        err "Failed to reach Hugging Face API."
        return 1
    fi

    local file_list=""
    file_list=$(printf '%s' "$json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
for entry in data:
    if entry.get("type") == "file":
        size = entry.get("size", 0)
        path = entry.get("path", "")
        if path:
            print(f"{size}\t{path}")
')
    if [[ -z "$file_list" ]]; then
        err "No files found or could not parse API response."
        return 1
    fi

    echo ""
    echo "${C_BOLD}Available files in ${repo}:${C_NC}"
    echo ""

    local i=0
    local paths=()
    local sizes=()
    while IFS=$'\t' read -r size path; do
        i=$((i+1))
        paths+=("$path")
        sizes+=("$size")
        local human_size
        human_size=$(numfmt --to=iec --suffix=B "$size" 2>/dev/null || echo "${size}B")
        printf "  [%2d] %-60s %10s\n" "$i" "$path" "$human_size"
    done <<< "$file_list"

    echo ""
    echo "  [A] Download ALL files"
    echo "  [S] Download all .safetensors + companion files (HF → GGUF ready)"
    echo "  [B] Back"
    echo ""

    local choice=""
    read -r -p "Select file number(s) (space-separated), 'A'/'S' for all, or 'B': " choice || return

    local selected_indices=()
    local pick_all=0
    case "${choice,,}" in
        a)
            pick_all=1
            for ((j=1; j<=i; j++)); do selected_indices+=("$j"); done
            ;;
        s)
            # Select every *.safetensors plus every *.index.json, config.json, tokenizer*
            for ((j=1; j<=i; j++)); do
                local p="${paths[$((j-1))]}"
                if [[ "$p" == *.safetensors ]] \
                   || [[ "$p" == *.index.json ]] \
                   || [[ "$(basename "$p")" == "config.json" ]] \
                   || [[ "$(basename "$p")" == "generation_config.json" ]] \
                   || [[ "$(basename "$p")" == "special_tokens_map.json" ]] \
                   || [[ "$(basename "$p")" == "tokenizer_config.json" ]] \
                   || [[ "$(basename "$p")" == "tokenizer.json" ]] \
                   || [[ "$(basename "$p")" == "tokenizer.model" ]] \
                   || [[ "$(basename "$p")" == "vocab.json" ]] \
                   || [[ "$(basename "$p")" == "merges.txt" ]]; then
                    selected_indices+=("$j")
                fi
            done
            ;;
        b)
            return 1
            ;;
        *)
            read -r -a selected_indices <<< "$choice"
            ;;
    esac

    if [[ ${#selected_indices[@]} -eq 0 ]]; then
        warn "No files selected."
        return 1
    fi

    # ── Companion-file auto-suggest ─────────────────────────
    # If the user picked .safetensors but skipped essential files for
    # HF → GGUF conversion, offer to add them automatically.
    if [[ "$pick_all" -eq 0 ]]; then
        local has_safetensors=0
        for idx in "${selected_indices[@]}"; do
            if [[ "${paths[$((idx-1))]}" == *.safetensors ]]; then
                has_safetensors=1
                break
            fi
        done

        if [[ "$has_safetensors" -eq 1 ]]; then
            local essential=(
                "config.json"
                "generation_config.json"
                "special_tokens_map.json"
                "tokenizer_config.json"
                "tokenizer.json"
                "tokenizer.model"
                "vocab.json"
                "merges.txt"
            )
            local missing=()
            local comp
            for comp in "${essential[@]}"; do
                # Already selected?
                local already=0
                for idx in "${selected_indices[@]}"; do
                    if [[ "$(basename "${paths[$((idx-1))]}")" == "$comp" ]]; then
                        already=1
                        break
                    fi
                done
                [[ "$already" -eq 1 ]] && continue
                # Available in repo?
                local avail=0
                for ((k=1; k<=i; k++)); do
                    if [[ "$(basename "${paths[$((k-1))]}")" == "$comp" ]]; then
                        avail=$k
                        break
                    fi
                done
                [[ "$avail" -gt 0 ]] && missing+=("$avail")
            done
            # Also grab any *.index.json
            for ((k=1; k<=i; k++)); do
                local p="${paths[$((k-1))]}"
                [[ "$p" != *.index.json ]] && continue
                local already=0
                for idx in "${selected_indices[@]}"; do
                    if [[ "${paths[$((idx-1))]}" == "$p" ]]; then
                        already=1
                        break
                    fi
                done
                [[ "$already" -eq 0 ]] && missing+=("$k")
            done

            if [[ ${#missing[@]} -gt 0 ]]; then
                echo ""
                warn "You selected .safetensors files."
                warn "To convert them to GGUF later (via [1] Package a model), you also need:"
                for idx in "${missing[@]}"; do
                    echo "    + ${paths[$((idx-1))]}"
                done
                if prompt_yn "Add these companion files to the download?" y; then
                    selected_indices+=("${missing[@]}")
                fi
            fi
        fi
    fi

    # Deduplicate
    local uniq_indices=()
    local seen=" "
    for idx in "${selected_indices[@]}"; do
        if [[ "$seen" != *" $idx "* ]]; then
            uniq_indices+=("$idx")
            seen+="$idx "
        fi
    done
    selected_indices=("${uniq_indices[@]}")

    local failed=0
    for idx in "${selected_indices[@]}"; do
        if ! [[ "$idx" =~ ^[0-9]+$ ]] || [[ "$idx" -lt 1 || "$idx" -gt "$i" ]]; then
            warn "Skipping invalid selection: $idx"
            continue
        fi
        local file_path="${paths[$((idx-1))]}"
        local file_size="${sizes[$((idx-1))]}"
        local file_url="https://huggingface.co/${repo}/resolve/${revision}/${file_path}"
        local out_file="${dest_dir}/${file_path}"

        mkdir -p "$(dirname "$out_file")"

        if [[ -f "$out_file" ]]; then
            local existing_size
            existing_size=$(stat -c%s "$out_file" 2>/dev/null || echo 0)
            if [[ "$existing_size" -eq "$file_size" ]]; then
                log "Skipping existing file: $file_path"
                continue
            else
                warn "File exists but size differs; re-downloading: $file_path"
            fi
        fi

        log "Downloading $file_path ($(numfmt --to=iec --suffix=B "$file_size" 2>/dev/null || echo "${file_size}B"))..."
        if ! curl -L --fail --progress-bar -o "$out_file" "$file_url"; then
            err "Download failed: $file_path"
            failed=$((failed+1))
        fi
    done

    if [[ "$failed" -gt 0 ]]; then
        err "$failed file(s) failed to download."
    else
        log "Download complete. Files saved in: $dest_dir"
    fi
}

# ─────────────────────────────────────────────────────────────
# Concatenate multi-part GGUF files
# ─────────────────────────────────────────────────────────────
concat_multipart() {
    local first_part="$1"
    local out_file="$2"

    if [[ -z "$first_part" || ! -f "$first_part" ]]; then
        err "First part not found: $first_part"
        return 1
    fi

    local base
    base="$(basename "$first_part")"

    case "$base" in
        *.safetensors)
            err "Refusing to concatenate .safetensors shards."
            err ""
            err "Safetensors shards are Hugging Face *source* files, not runtime files."
            err "Each shard has its own header. Concatenating them with 'cat'"
            err "would produce a corrupt file that no loader can read."
            err ""
            err "To use a sharded safetensors model with Strata:"
            err "  1. Download the ENTIRE repository:"
            err "       - all *.safetensors shards"
            err "       - config.json"
            err "       - model.safetensors.index.json"
            err "       - tokenizer.model / tokenizer.json"
            err "       - tokenizer_config.json, special_tokens_map.json"
            err "       - generation_config.json (if present)"
            err "  2. Menu → [1] Package a model."
            err "  3. Choose [1] Hugging Face model directory."
            err "  4. Point to the directory containing ALL of the above."
            err "The script will run convert_hf_to_gguf.py on the directory."
            return 1
            ;;
        *.gguf|*.gguf.*|*.gguf-split-*)
            ;;
        *)
            err "Refusing to concatenate non-GGUF file: $base"
            err "Only GGUF multi-part files are supported:"
            err "  - model-00001-of-00005.gguf"
            err "  - model.Q4_K_M.gguf.part1of2"
            err "  - model.Q4_K_M.gguf-split-a"
            return 1
            ;;
    esac

    local dir
    dir="$(dirname "$first_part")"

    local glob_pattern=""
    local default_out=""
    if [[ "$base" =~ ^(.+)-00001-of-[0-9]{5}\.gguf$ ]]; then
        glob_pattern="${BASH_REMATCH[1]}"-*-of-*.gguf
        default_out="${dir}/${BASH_REMATCH[1]}.gguf"
    elif [[ "$base" =~ ^(.+)\.gguf\.part1of([0-9]+)$ ]]; then
        glob_pattern="${BASH_REMATCH[1]}.gguf.part"*of"${BASH_REMATCH[2]}"
        default_out="${dir}/${BASH_REMATCH[1]}.gguf"
    elif [[ "$base" =~ ^(.+)\.gguf-split-a$ ]]; then
        glob_pattern="${BASH_REMATCH[1]}.gguf-split-*"
        default_out="${dir}/${BASH_REMATCH[1]}.gguf"
    else
        err "Could not detect multi-part pattern from: $base"
        err "Expected one of:"
        err "  - *-00001-of-NNNNN.gguf"
        err "  - *.gguf.part1ofN"
        err "  - *.gguf-split-a"
        return 1
    fi

    # shellcheck disable=SC2086
    local parts=($dir/$glob_pattern)
    if [[ ${#parts[@]} -lt 2 ]]; then
        err "Expected at least 2 parts, found ${#parts[@]} matching: $glob_pattern"
        return 1
    fi

    log "Found ${#parts[@]} parts:"
    for p in "${parts[@]}"; do
        echo "  - $(basename "$p")"
    done

    [[ -z "$out_file" ]] && out_file="$default_out"

    if [[ -f "$out_file" ]]; then
        warn "Output file already exists: $out_file"
        if ! prompt_yn "Overwrite?" n; then
            log "Aborted."
            return 1
        fi
    fi

    log "Concatenating ${#parts[@]} parts into $out_file ..."
    if cat "${parts[@]}" > "$out_file"; then
        local total_size
        total_size=$(stat -c%s "$out_file" 2>/dev/null || echo "?")
        log "Success: $out_file ($(numfmt --to=iec --suffix=B "$total_size" 2>/dev/null || echo "${total_size}B"))"
    else
        err "Concatenation failed."
        return 1
    fi
}

# ─────────────────────────────────────────────────────────────
# Pipeline steps
# ─────────────────────────────────────────────────────────────
run_iq_pack() {
    local gguf_input="$1"
    local pack_out="$2"
    local extra_args=()
    [[ "$COMPAT_BF16" -eq 1 ]] && extra_args+=("--compat-bf16")

    local iq_script=""
    if [[ -f "$STRATA_DIR/tools/iq_pack.py" ]]; then
        iq_script="$STRATA_DIR/tools/iq_pack.py"
    elif [[ -f "$STRATA_DIR/terminal/tools/iq_pack.py" ]]; then
        iq_script="$STRATA_DIR/terminal/tools/iq_pack.py"
    else
        err "iq_pack.py not found in Strata tree."
        return 1
    fi

    export PYTHONPATH="$LLAMA_DIR/gguf-py:${PYTHONPATH:-}"
    log "Running iq_pack.py..."
    "$PYTHON_BIN" "$iq_script" --gguf "$gguf_input" --out "$pack_out" "${extra_args[@]}"
    log "iq_pack complete. Pack at: $pack_out"
}

run_qwen4_split() {
    local gguf_input="$1"
    local trunk_out="$2"
    local script=""
    if [[ -f "$STRATA_DIR/terminal/tools/qwen4_split_gguf.py" ]]; then
        script="$STRATA_DIR/terminal/tools/qwen4_split_gguf.py"
    elif [[ -f "$STRATA_DIR/tools/qwen4_split_gguf.py" ]]; then
        script="$STRATA_DIR/tools/qwen4_split_gguf.py"
    else
        err "qwen4_split_gguf.py not found."
        return 1
    fi
    log "Running qwen4_split_gguf.py..."
    "$PYTHON_BIN" "$script" --gguf "$gguf_input" --out "$trunk_out"
    log "Qwen4 split complete: $trunk_out"
}

run_make_profile() {
    local trace="$1"
    local out="$2"
    local script=""
    if [[ -f "$STRATA_DIR/tools/make_profile.py" ]]; then
        script="$STRATA_DIR/tools/make_profile.py"
    else
        warn "make_profile.py not found. Skipping."
        return 0
    fi
    log "Running make_profile.py..."
    "$PYTHON_BIN" "$script" "$trace" --out "$out"
    log "Profile generated: $out"
}

run_mtp_rt() {
    local mtp_input="$1"
    local out="$2"
    local script=""
    if [[ -f "$STRATA_DIR/terminal/tools/qwen4_mtp_rt.py" ]]; then
        script="$STRATA_DIR/terminal/tools/qwen4_mtp_rt.py"
    elif [[ -f "$STRATA_DIR/tools/qwen4_mtp_rt.py" ]]; then
        script="$STRATA_DIR/tools/qwen4_mtp_rt.py"
    else
        warn "qwen4_mtp_rt.py not found. Skipping."
        return 0
    fi
    log "Running qwen4_mtp_rt.py..."
    "$PYTHON_BIN" "$script" --gguf "$mtp_input" --out "$out"
    log "MTP pack generated: $out"
}

run_full_pipeline() {
    if [[ -z "$MODEL_PATH" ]] || [[ -z "$OUT_DIR" ]]; then
        err "MODEL_PATH and OUT_DIR must be set."
        return 1
    fi

    log "Starting full packaging pipeline."
    ensure_env
    mkdir -p "$OUT_DIR"

    local gguf_input=""
    if [[ -d "$MODEL_PATH" ]]; then
        local converted="$WORKDIR/converted.gguf"
        convert_hf_to_gguf "$MODEL_PATH" "$converted"
        gguf_input="$converted"
    elif [[ -f "$MODEL_PATH" && "$MODEL_PATH" == *.gguf ]]; then
        gguf_input="$MODEL_PATH"
    else
        err "Model not found or unsupported format: $MODEL_PATH"
        return 1
    fi

    local pack_input="$gguf_input"
    if [[ "$QWEN4" -eq 1 ]]; then
        local effective_arch="$GGUF_ARCH"
        if [[ -z "$effective_arch" && -f "$gguf_input" ]]; then
            local raw
            raw=$(read_gguf_metadata "$gguf_input")
            parse_gguf_metadata "$raw"
            effective_arch="$GGUF_ARCH"
        fi
        case "$effective_arch" in
            qwen4exp|q4_35b)
                local trunk="$WORKDIR/trunk40.gguf"
                run_qwen4_split "$gguf_input" "$trunk"
                pack_input="$trunk"
                ;;
            *)
                warn "Qwen4 split was enabled, but detected architecture is '${effective_arch:-unknown}' — not qwen4exp/q4_35b."
                warn "Skipping Qwen4 split; continuing with the remaining selected options."
                ;;
        esac
    fi

    local pack_dir="$OUT_DIR/pack"
    run_iq_pack "$pack_input" "$pack_dir"

    if [[ "$PLE_RESTAMP" -eq 1 ]]; then
        local ple_out="$OUT_DIR/$(gguf2strata_filename "$MODEL_PATH")"
        restamp_ple "$gguf_input" "$ple_out"
    fi

    if [[ "$MAKE_PROFILE" -eq 1 ]]; then
        if [[ -z "$TRACE_FILE" ]]; then
            warn "--profile requested but no trace file provided. Skipping."
        elif [[ ! -f "$TRACE_FILE" ]]; then
            warn "Trace file not found: $TRACE_FILE. Skipping."
        else
            run_make_profile "$TRACE_FILE" "$OUT_DIR/expert-profile.bin"
        fi
    fi

    if [[ "$MTP" -eq 1 ]]; then
        if [[ -z "$MTP_PATH" ]]; then
            warn "--mtp requested but no path provided. Skipping."
        elif [[ ! -e "$MTP_PATH" ]]; then
            warn "MTP path not found: $MTP_PATH. Skipping."
        else
            run_mtp_rt "$MTP_PATH" "$OUT_DIR/rt"
        fi
    fi

    log "Pipeline complete. Pack: $pack_dir"
    if [[ "$PLE_RESTAMP" -eq 1 ]]; then
        log "Final GGUF: $OUT_DIR/$(gguf2strata_filename "$MODEL_PATH")"
    fi
}

# ─────────────────────────────────────────────────────────────
# Prompt helpers
# ─────────────────────────────────────────────────────────────
wiz_read() {
    local _varname="$1" _prompt="$2" _default="${3:-}"
    local _value=""
    if [[ -n "$_default" ]]; then
        if ! read -r -p "$_prompt [$_default]: " _value; then return 1; fi
        _value="${_value:-$_default}"
    else
        if ! read -r -p "$_prompt: " _value; then return 1; fi
    fi
    printf -v "$_varname" '%s' "$_value"
    return 0
}

prompt_yn() {
    local prompt="$1"
    local default="${2:-y}"
    local hint
    if [[ "$default" == "y" ]]; then hint="[Y/n]"; else hint="[y/N]"; fi
    local answer=""
    if ! read -r -p "$prompt $hint: " answer; then return 1; fi
    answer="${answer:-$default}"
    case "${answer,,}" in
        y|yes) return 0 ;;
        *)     return 1 ;;
    esac
}

pause_enter() {
    read -r -p "Press Enter to continue..." _ || true
}

# ─────────────────────────────────────────────────────────────
# Wizard: main menu
# ─────────────────────────────────────────────────────────────
wizard_main() {
    while true; do
        clear || true
        echo ""
        echo "${C_BOLD}══════════════════════════════════════════════════════════${C_NC}"
        echo "${C_BOLD}                   gguf2strata — Interactive${C_NC}"
        echo "${C_BOLD}══════════════════════════════════════════════════════════${C_NC}"
        echo " What would you like to do today?"
        echo ""
        echo "  ${C_GREEN}[1]${C_NC} Package a model (full pipeline)"
        echo "  ${C_GREEN}[2]${C_NC} Just fix a PLE GGUF"
        echo "  ${C_GREEN}[3]${C_NC} Just split a Qwen4 GGUF"
        echo "  ${C_GREEN}[4]${C_NC} Generate a profile from a trace"
        echo "  ${C_GREEN}[5]${C_NC} Advanced / individual steps"
        echo "  ${C_GREEN}[6]${C_NC} Download a model from Hugging Face"
        echo "  ${C_GREEN}[7]${C_NC} Concatenate multi-part GGUF files"
        echo "  ${C_GREEN}[0]${C_NC} Exit"
        echo "${C_BOLD}══════════════════════════════════════════════════════════${C_NC}"
        local choice=""
        if ! read -r -p "Choice > " choice; then echo ""; return 0; fi
        case "$choice" in
            1) wizard_full_pipeline ;;
            2) wizard_ple_only ;;
            3) wizard_qwen4_only ;;
            4) wizard_profile_only ;;
            5) wizard_advanced ;;
            6) wizard_hf_download ;;
            7) wizard_concat_multipart ;;
            0|q|Q) return 0 ;;
            *) echo "Invalid choice."; sleep 1 ;;
        esac
    done
}

# ─────────────────────────────────────────────────────────────
# Wizard: Hugging Face download
# ─────────────────────────────────────────────────────────────
wizard_hf_download() {
    local repo="" revision="main" dest=""

    clear || true
    echo ""
    echo "${C_BOLD}═══ Download from Hugging Face ═══${C_NC}"
    echo ""
    echo "Enter the repository in the form 'user/model'."
    echo "Example: cloudyu/Mixtral_13Bx2_MOE_22B"
    echo ""
    echo "Tip: pick [S] at the file selection to grab all .safetensors"
    echo "plus the companion files needed for HF → GGUF conversion."
    echo ""

    wiz_read repo "Repository" || return
    if [[ -z "$repo" ]]; then
        err "Repository is required."
        pause_enter
        return
    fi

    wiz_read revision "Revision (branch/tag/commit)" "main" || return
    wiz_read dest "Destination directory" "./downloads" || return

    download_from_hf "$repo" "$revision" "$dest"

    pause_enter
}

# ─────────────────────────────────────────────────────────────
# Wizard: concatenate multi-part
# ─────────────────────────────────────────────────────────────
wizard_concat_multipart() {
    local first_part="" out_file="" default_out=""

    clear || true
    echo ""
    echo "${C_BOLD}═══ Concatenate multi-part GGUF ═══${C_NC}"
    echo ""
    echo "Point to the FIRST part of the split model."
    echo "Supported naming patterns:"
    echo "  - model-Q4_K_M-00001-of-00003.gguf"
    echo "  - model.Q4_K_M.gguf.part1of2"
    echo "  - model.Q4_K_M.gguf-split-a"
    echo ""
    echo "NOTE: .safetensors shards are NOT multi-part GGUFs."
    echo "      Use [1] Package a model → [1] Hugging Face model directory"
    echo "      for sharded safetensors instead."
    echo ""

    wiz_read first_part "First part path" || return
    if [[ ! -f "$first_part" ]]; then
        err "File not found: $first_part"
        pause_enter
        return
    fi

    case "$(basename "$first_part")" in
        *.safetensors)
            err "That's a .safetensors file, not a multi-part GGUF."
            err "Safetensors shards cannot be concatenated with 'cat'."
            err ""
            err "Use [1] Package a model → [1] Hugging Face model directory,"
            err "pointing to a folder that contains ALL files of the repository"
            err "(including config.json, *.index.json, tokenizer*)."
            pause_enter
            return
            ;;
        *.gguf|*.gguf.*|*.gguf-split-*) ;;
        *)
            err "Not a GGUF file: $(basename "$first_part")"
            err "Concatenation only works for GGUF multi-part files."
            pause_enter
            return
            ;;
    esac

    if [[ "$first_part" =~ ^(.+)-00001-of-[0-9]{5}\.gguf$ ]]; then
        default_out="$(dirname "$first_part")/${BASH_REMATCH[1]}.gguf"
    elif [[ "$first_part" =~ ^(.+)\.gguf\.part1of[0-9]+$ ]]; then
        default_out="$(dirname "$first_part")/${BASH_REMATCH[1]}.gguf"
    elif [[ "$first_part" =~ ^(.+)\.gguf-split-a$ ]]; then
        default_out="$(dirname "$first_part")/${BASH_REMATCH[1]}.gguf"
    else
        default_out="${first_part%.gguf}.merged.gguf"
    fi

    wiz_read out_file "Output GGUF path" "$default_out" || return

    if prompt_yn "Concatenate parts into '$out_file'?" y; then
        concat_multipart "$first_part" "$out_file"
    else
        log "Cancelled."
    fi
    pause_enter
}

# ─────────────────────────────────────────────────────────────
# Wizard: full pipeline
# ─────────────────────────────────────────────────────────────
wizard_full_pipeline() {
    local source_type="" source_path="" c
    local total=4

    COMPAT_BF16=1; PLE_RESTAMP=0; QWEN4=0
    MAKE_PROFILE=0; TRACE_FILE=""
    MTP=0; MTP_PATH=""
    METADATA_OK=0; SUGGEST_QWEN4=0; SUGGEST_PLE=0; SUGGEST_MTP=0
    GGUF_ARCH=""; GGUF_NAME=""; GGUF_TENSOR_COUNT=0

    clear || true
    echo ""
    echo "${C_BOLD}═══ Full packaging pipeline ═══${C_NC}"
    echo ""
    echo "${C_BOLD}Step 1/$total — Source${C_NC}"
    echo "  What are you packaging?"
    echo "    [1] Hugging Face model directory (will be converted to GGUF)"
    echo "    [2] Existing GGUF file"
    echo "    [B] Back to main menu"
    if ! read -r -p "Choice > " c; then return; fi
    case "$c" in
        1) source_type="hf" ;;
        2) source_type="gguf" ;;
        b|B) return ;;
        *) err "Invalid choice"; sleep 1; return ;;
    esac

    echo ""
    echo "${C_BOLD}Step 2/$total — Paths${C_NC}"
    if [[ "$source_type" == "hf" ]]; then
        wiz_read source_path "Hugging Face model directory" || return
    else
        wiz_read source_path "GGUF file path" || return
    fi
    MODEL_PATH="$source_path"

    if [[ ! -e "$source_path" ]]; then
        err "Path not found: $source_path"
        sleep 2
        return
    fi

    info "Reading metadata..."
    local raw=""
    if [[ "$source_type" == "gguf" ]]; then
        raw=$(read_gguf_metadata "$source_path")
    else
        raw=$(read_hf_metadata "$source_path")
    fi
    parse_gguf_metadata "$raw"
    if [[ "$METADATA_OK" -eq 1 ]]; then
        log "Detected: arch='${GGUF_ARCH:-?}' name='${GGUF_NAME:-?}' tensors=$GGUF_TENSOR_COUNT"
    else
        warn "Could not parse metadata; suggestions disabled."
    fi

    local default_out
    default_out="$(gguf2strata_dirname "$source_path")"
    wiz_read OUT_DIR "Output directory" "$default_out" || return

    echo ""
    echo "${C_BOLD}Step 3/$total — Extra steps (all optional)${C_NC}"

    if prompt_yn "  Enable BF16 compatibility (recommended)?" y; then
        COMPAT_BF16=1
    else
        COMPAT_BF16=0
    fi

    local ple_default="n"
    [[ "$SUGGEST_PLE" -eq 1 ]] && ple_default="y"
    local ple_note=""
    [[ "$SUGGEST_PLE" -eq 1 ]] && ple_note=" (suggested: PLE tensors found)"
    if prompt_yn "  Re-stamp PLE header?${ple_note}" "$ple_default"; then
        PLE_RESTAMP=1
    else
        PLE_RESTAMP=0
    fi

    local qwen4_default="n"
    [[ "$SUGGEST_QWEN4" -eq 1 ]] && qwen4_default="y"
    local qwen4_note=""
    [[ "$SUGGEST_QWEN4" -eq 1 ]] && qwen4_note=" (suggested: Qwen4 architecture detected)"
    if prompt_yn "  Run Qwen4 split before packing?${qwen4_note}" "$qwen4_default"; then
        QWEN4=1
    else
        QWEN4=0
    fi

    if prompt_yn "  Generate expert profile after packaging?" n; then
        MAKE_PROFILE=1
        wiz_read TRACE_FILE "  Trace file path" || true
    else
        MAKE_PROFILE=0
        TRACE_FILE=""
    fi

    local mtp_default="n"
    [[ "$SUGGEST_MTP" -eq 1 ]] && mtp_default="y"
    local mtp_note=""
    [[ "$SUGGEST_MTP" -eq 1 ]] && mtp_note=" (suggested: MTP block found)"
    if prompt_yn "  Package MTP block?${mtp_note}" "$mtp_default"; then
        MTP=1
        wiz_read MTP_PATH "  MTP path (GGUF or safetensors)" || true
    else
        MTP=0
        MTP_PATH=""
    fi

    echo ""
    echo "${C_BOLD}Step 4/$total — Review${C_NC}"
    echo "  Input:    $MODEL_PATH ($source_type)"
    echo "  Output:   $OUT_DIR"
    echo "  BF16:     $([ "$COMPAT_BF16" -eq 1 ] && echo enabled || echo disabled)"
    echo "  PLE:      $([ "$PLE_RESTAMP" -eq 1 ] && echo enabled || echo disabled)"
    if [[ "$QWEN4" -eq 1 ]]; then
        case "$GGUF_ARCH" in
            qwen4exp|q4_35b)
                echo "  Qwen4:    enabled"
                ;;
            *)
                echo "  Qwen4:    requested but will be SKIPPED (arch '${GGUF_ARCH:-unknown}' is not qwen4exp/q4_35b)"
                ;;
        esac
    else
        echo "  Qwen4:    disabled"
    fi
    if [[ "$MAKE_PROFILE" -eq 1 ]]; then
        echo "  Profile:  enabled (trace: ${TRACE_FILE:-?})"
    else
        echo "  Profile:  disabled"
    fi
    if [[ "$MTP" -eq 1 ]]; then
        echo "  MTP:      enabled (path: ${MTP_PATH:-?})"
    else
        echo "  MTP:      disabled"
    fi
    if [[ "$PLE_RESTAMP" -eq 1 ]]; then
        echo "  Final:    $OUT_DIR/$(gguf2strata_filename "$MODEL_PATH")"
    fi
    echo ""

    if ! prompt_yn "Proceed?" y; then
        log "Cancelled."
        pause_enter
        return
    fi

    run_full_pipeline
    echo ""
    pause_enter
}

# ─────────────────────────────────────────────────────────────
# Wizard: PLE only
# ─────────────────────────────────────────────────────────────
wizard_ple_only() {
    local input_gguf="" output_gguf="" default_out=""

    clear || true
    echo ""
    echo "${C_BOLD}═══ PLE re-stamp ═══${C_NC}"
    echo ""
    echo "This applies 'general.architecture = strata-ple' to a GGUF header."
    echo "Use it for PLE/engram table GGUFs, not the main model GGUF."
    echo ""

    wiz_read input_gguf "Input GGUF path" || return
    if [[ ! -f "$input_gguf" ]]; then
        err "File not found: $input_gguf"
        pause_enter
        return
    fi

    default_out="$(dirname "$input_gguf")/$(gguf2strata_filename "$input_gguf")"
    wiz_read output_gguf "Output GGUF path" "$default_out" || return

    if ! prompt_yn "Re-stamp '$input_gguf' -> '$output_gguf'?" y; then
        log "Cancelled."
        pause_enter
        return
    fi

    restamp_ple "$input_gguf" "$output_gguf"
    pause_enter
}

# ─────────────────────────────────────────────────────────────
# Wizard: Qwen4 only
# ─────────────────────────────────────────────────────────────
wizard_qwen4_only() {
    local input_gguf="" trunk_out=""

    clear || true
    echo ""
    echo "${C_BOLD}═══ Qwen4 split ═══${C_NC}"
    echo ""
    echo "Runs qwen4_split_gguf.py to produce trunk40.gguf."
    echo "Only works for qwen4exp/q4_35b architectures."
    echo ""

    wiz_read input_gguf "Input Qwen4 GGUF path" || return
    if [[ ! -f "$input_gguf" ]]; then
        err "File not found: $input_gguf"
        pause_enter
        return
    fi

    local raw
    raw=$(read_gguf_metadata "$input_gguf")
    parse_gguf_metadata "$raw"
    case "$GGUF_ARCH" in
        qwen4exp|q4_35b)
            log "Detected architecture: $GGUF_ARCH (supported)"
            ;;
        *)
            warn "Detected architecture: '${GGUF_ARCH:-unknown}' — not qwen4exp/q4_35b."
            warn "qwen4_split_gguf.py will refuse to process this file."
            if ! prompt_yn "Continue anyway?" n; then
                pause_enter
                return
            fi
            ;;
    esac

    wiz_read trunk_out "Output trunk GGUF path" "$WORKDIR/trunk40.gguf" || return

    ensure_env

    if ! prompt_yn "Split '$input_gguf' -> '$trunk_out'?" y; then
        log "Cancelled."
        pause_enter
        return
    fi

    run_qwen4_split "$input_gguf" "$trunk_out"
    pause_enter
}

# ─────────────────────────────────────────────────────────────
# Wizard: profile only
# ─────────────────────────────────────────────────────────────
wizard_profile_only() {
    local trace="" out_profile=""

    clear || true
    echo ""
    echo "${C_BOLD}═══ Generate profile ═══${C_NC}"
    echo ""

    wiz_read trace "Trace file path" || return
    if [[ ! -f "$trace" ]]; then
        err "File not found: $trace"
        pause_enter
        return
    fi

    wiz_read out_profile "Output profile path" "./expert-profile.bin" || return

    ensure_env
    run_make_profile "$trace" "$out_profile"
    pause_enter
}

# ─────────────────────────────────────────────────────────────
# Wizard: advanced
# ─────────────────────────────────────────────────────────────
adv_iq_pack() {
    local gguf="" out=""
    wiz_read gguf "Input GGUF path" || return
    [[ -f "$gguf" ]] || { err "File not found: $gguf"; pause_enter; return; }
    wiz_read out "Output pack directory" "./pack" || return
    ensure_env
    run_iq_pack "$gguf" "$out"
    pause_enter
}

adv_ple() {
    local gguf="" out="" default_out=""
    wiz_read gguf "Input GGUF path" || return
    [[ -f "$gguf" ]] || { err "File not found: $gguf"; pause_enter; return; }
    default_out="$(dirname "$gguf")/$(gguf2strata_filename "$gguf")"
    wiz_read out "Output GGUF path" "$default_out" || return
    restamp_ple "$gguf" "$out"
    pause_enter
}

adv_qwen4() {
    local gguf="" out=""
    wiz_read gguf "Input Qwen4 GGUF path" || return
    [[ -f "$gguf" ]] || { err "File not found: $gguf"; pause_enter; return; }
    wiz_read out "Output trunk GGUF" "$WORKDIR/trunk40.gguf" || return
    ensure_env
    run_qwen4_split "$gguf" "$out"
    pause_enter
}

adv_profile() {
    local trace="" out=""
    wiz_read trace "Trace file path" || return
    [[ -f "$trace" ]] || { err "File not found: $trace"; pause_enter; return; }
    wiz_read out "Output profile" "./expert-profile.bin" || return
    ensure_env
    run_make_profile "$trace" "$out"
    pause_enter
}

adv_mtp() {
    local mtp="" out=""
    wiz_read mtp "MTP path (GGUF or safetensors)" || return
    [[ -e "$mtp" ]] || { err "Not found: $mtp"; pause_enter; return; }
    wiz_read out "Output MTP pack directory" "./rt" || return
    ensure_env
    run_mtp_rt "$mtp" "$out"
    pause_enter
}

wizard_advanced() {
    local c
    while true; do
        clear || true
        echo ""
        echo "${C_BOLD}═══ Advanced / individual steps ═══${C_NC}"
        echo ""
        echo "  ${C_GREEN}[1]${C_NC} Run iq_pack.py only"
        echo "  ${C_GREEN}[2]${C_NC} Run PLE re-stamp only"
        echo "  ${C_GREEN}[3]${C_NC} Run qwen4_split_gguf.py only"
        echo "  ${C_GREEN}[4]${C_NC} Run make_profile.py only"
        echo "  ${C_GREEN}[5]${C_NC} Run qwen4_mtp_rt.py only"
        echo "  ${C_GREEN}[6]${C_NC} Re-install system dependencies"
        echo "  ${C_GREEN}[7]${C_NC} Re-clone Strata and llama.cpp"
        echo "  ${C_GREEN}[B]${C_NC} Back"
        echo ""
        if ! read -r -p "Choice > " c; then return; fi
        case "$c" in
            1) adv_iq_pack ;;
            2) adv_ple ;;
            3) adv_qwen4 ;;
            4) adv_profile ;;
            5) adv_mtp ;;
            6) install_system_deps; pause_enter ;;
            7) rm -rf "$STRATA_DIR" "$LLAMA_DIR"; prepare_repos; pause_enter ;;
            b|B) return ;;
            *) echo "Invalid choice."; sleep 1 ;;
        esac
    done
}

# ─────────────────────────────────────────────────────────────
# CLI usage
# ─────────────────────────────────────────────────────────────
usage() {
    cat <<'USAGE'
gguf2strata.sh — Package models for Strata.

USAGE:
  ./gguf2strata.sh                 (interactive wizard)
  ./gguf2strata.sh [options]       (CLI mode)

REQUIRED (CLI packaging mode):
  --model-path <path>     HF directory or .gguf file
  --out <dir>             Output directory

OPTIONS:
  --workdir <dir>         Work directory (default: ./strata-work)
  --compat-bf16           Pass --compat-bf16 to iq_pack.py (default)
  --no-compat-bf16        Disable --compat-bf16
  --ple-restamp           Re-stamp a PLE GGUF header
  --qwen4                 Run qwen4_split_gguf.py before iq_pack.py
                          (skipped automatically if arch is not qwen4exp/q4_35b)
  --profile               Run make_profile.py after packaging
  --trace <file>          Trace file for --profile
  --mtp                   Run qwen4_mtp_rt.py after packaging
  --mtp-path <path>       MTP block (GGUF or safetensors)
  --skip-deps             Skip automatic system-dependency install

DOWNLOAD (CLI mode):
  --hf-download <repo>    Download a model from Hugging Face
  --hf-revision <rev>     Revision for --hf-download (default: main)
  --hf-dest <dir>         Destination for --hf-download (default: ./downloads)

CONCAT (CLI mode):
  --concat <first-part>   Concatenate multi-part GGUF starting at <first-part>
  --concat-out <file>     Output file for --concat

GENERAL:
  --help, -h              Show this help

EXAMPLES:
  ./gguf2strata.sh --model-path ./Qwen4-35B-A3B --out ./packs/qwen4 --qwen4
  ./gguf2strata.sh --model-path ./engram-Q8_0.gguf --out ./packs/engram --ple-restamp
  ./gguf2strata.sh --hf-download cloudyu/Mixtral_13Bx2_MOE_22B --hf-dest ./downloads
  ./gguf2strata.sh --concat ./downloads/model-00001-of-00003.gguf --concat-out ./downloads/model.gguf
USAGE
}

parse_cli_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --model-path)     MODEL_PATH="$2"; shift 2 ;;
            --out)            OUT_DIR="$2"; shift 2 ;;
            --workdir)        WORKDIR="$2"; shift 2 ;;
            --compat-bf16)    COMPAT_BF16=1; shift ;;
            --no-compat-bf16) COMPAT_BF16=0; shift ;;
            --ple-restamp)    PLE_RESTAMP=1; shift ;;
            --qwen4)          QWEN4=1; shift ;;
            --profile)        MAKE_PROFILE=1; shift ;;
            --trace)          TRACE_FILE="$2"; shift 2 ;;
            --mtp)            MTP=1; shift ;;
            --mtp-path)       MTP_PATH="$2"; shift 2 ;;
            --skip-deps)      SKIP_DEPS=1; shift ;;
            --hf-download)    HF_DOWNLOAD=1; HF_REPO="$2"; shift 2 ;;
            --hf-revision)    HF_REVISION="$2"; shift 2 ;;
            --hf-dest)        HF_DEST="$2"; shift 2 ;;
            --concat)         CONCAT=1; CONCAT_FIRST="$2"; shift 2 ;;
            --concat-out)     CONCAT_OUT="$2"; shift 2 ;;
            --help|-h)        usage; exit 0 ;;
            *)
                err "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done

    if [[ "$HF_DOWNLOAD" -eq 1 ]]; then
        [[ -n "$HF_REPO" ]] || { err "--hf-download requires a repository."; exit 1; }
        return 0
    fi
    if [[ "$CONCAT" -eq 1 ]]; then
        [[ -n "$CONCAT_FIRST" ]] || { err "--concat requires a first-part path."; exit 1; }
        return 0
    fi
    if [[ -z "$MODEL_PATH" || -z "$OUT_DIR" ]]; then
        err "--model-path and --out are required in CLI packaging mode."
        usage
        exit 1
    fi
}

# ─────────────────────────────────────────────────────────────
# Dispatcher
# ─────────────────────────────────────────────────────────────
main() {
    if [[ $# -eq 0 ]]; then
        if [[ ! -t 0 ]]; then
            err "Interactive mode requires a terminal (stdin is not a TTY)."
            echo "Run with --help for CLI usage, or invoke from a terminal."
            exit 1
        fi
        wizard_main
        return
    fi

    parse_cli_args "$@"

    if [[ "$HF_DOWNLOAD" -eq 1 ]]; then
        download_from_hf "$HF_REPO" "$HF_REVISION" "$HF_DEST"
        return
    fi

    if [[ "$CONCAT" -eq 1 ]]; then
        concat_multipart "$CONCAT_FIRST" "$CONCAT_OUT"
        return
    fi

    run_full_pipeline
}

main "$@"
