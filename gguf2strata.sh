#!/usr/bin/env bash
#
# gguf2strata.sh — Package models for Strata.
#
# Converts Hugging Face models to GGUF when needed, runs Strata's iq_pack.py
# with --compat-bf16 by default, optionally re-stamps PLE headers, and can
# run Qwen4 split / profile / MTP steps.
#
# Run with no arguments for an interactive wizard.
# Run with --help for CLI usage.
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

# Settings (shared by CLI and wizard)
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

# GGUF detection results
GGUF_VERSION=""
GGUF_ARCH=""
GGUF_NAME=""
GGUF_TENSOR_COUNT=0
METADATA_OK=0
SUGGEST_QWEN4=0
SUGGEST_PLE=0
SUGGEST_MTP=0

# ─────────────────────────────────────────────────────────────
# Logging
# ─────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
    C_GREEN=$'\033[0;32m'; C_YELLOW=$'\033[0;33m'; C_RED=$'\033[0;31m'
    C_BLUE=$'\033[0;34m';  C_CYAN=$'\033[0;36m';  C_BOLD=$'\033[1m'; C_NC=$'\033[0m'
else
    C_GREEN=""; C_YELLOW=""; C_RED=""; C_BLUE=""; C_CYAN=""; C_BOLD=""; C_NC=""
fi

log()  { echo "${C_GREEN}[gguf2strata]${C_NC} $*"; }
info() { echo "${C_BLUE}[gguf2strata]${C_NC} $*"; }
warn() { echo "${C_YELLOW}[gguf2strata] WARN:${C_NC} $*" >&2; }
err()  { echo "${C_RED}[gguf2strata] ERROR:${C_NC} $*" >&2; }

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
        return
    fi

    local missing=()
    local tools=(python3 pip3 git cmake ninja)
    for t in "${tools[@]}"; do
        command -v "$t" >/dev/null 2>&1 || missing+=("$t")
    done
    if [[ ${#missing[@]} -eq 0 ]] \
       && python3 -c "import numpy, jinja2, regex, yaml, tqdm" 2>/dev/null; then
        log "Core tools and Python libraries already present."
        return
    fi

    local distro
    distro=$(detect_distro)
    log "Detected distro: $distro"

    case "$distro" in
        arch)
            log "Installing packages via pacman..."
            sudo pacman -Sy --needed --noconfirm \
                python python-pip git cmake ninja base-devel \
                python-virtualenv python-numpy python-jinja python-regex \
                python-yaml python-tqdm python-requests python-pillow python-psutil
            ;;
        debian)
            log "Installing packages via apt..."
            sudo apt-get update
            sudo apt-get install -y \
                python3 python3-pip python3-venv git cmake ninja-build build-essential \
                python3-numpy python3-jinja2 python3-regex python3-yaml \
                python3-tqdm python3-requests python3-pil python3-psutil
            ;;
        fedora)
            log "Installing packages via dnf..."
            sudo dnf install -y \
                python3 python3-pip python3-virtualenv git cmake ninja-build \
                gcc gcc-c++ make python3-numpy python3-jinja2 python3-regex \
                python3-pyyaml python3-tqdm python3-requests python3-pillow python3-psutil
            ;;
        *)
            warn "Unknown distro. Install these manually:"
            warn "  Tools:  python3, pip, git, cmake, ninja, C++ compiler"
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

# ─────────────────────────────────────────────────────────────
# GGUF metadata reader (pure struct, no gguf-py dependency)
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

        is_qwen4 = "qwen4" in arch.lower() or arch in ("q4_35b", "qwen4exp")
        has_mtp  = any(t.startswith("blk.40.") or "mtp" in t.lower()
                       or "nextn" in t.lower() for t in tensors)
        has_ple  = any("ple" in t.lower() or "engram" in t.lower()
                       for t in tensors)

        print(f"METADATA_GGUF_VERSION={ver}")
        print(f"METADATA_ARCH={arch}")
        print(f"METADATA_NAME={name}")
        print(f"METADATA_TENSOR_COUNT={len(tensors)}")
        print(f"METADATA_SUGGEST_QWEN4={int(is_qwen4 or has_mtp)}")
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
is_qwen4 = "qwen4" in arch.lower()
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
    GGUF_VERSION=""
    GGUF_ARCH=""
    GGUF_NAME=""
    GGUF_TENSOR_COUNT=0
    METADATA_OK=0
    SUGGEST_QWEN4=0
    SUGGEST_PLE=0
    SUGGEST_MTP=0

    while IFS='=' read -r k v; do
        case "$k" in
            METADATA_ERROR)         METADATA_OK=0 ;;
            METADATA_GGUF_VERSION)  GGUF_VERSION="$v"; METADATA_OK=1 ;;
            METADATA_ARCH)          GGUF_ARCH="$v" ;;
            METADATA_NAME)          GGUF_NAME="$v" ;;
            METADATA_TENSOR_COUNT)  GGUF_TENSOR_COUNT="$v" ;;
            METADATA_SUGGEST_QWEN4) SUGGEST_QWEN4="$v" ;;
            METADATA_SUGGEST_PLE)   SUGGEST_PLE="$v" ;;
            METADATA_SUGGEST_MTP)   SUGGEST_MTP="$v" ;;
        esac
    done <<< "$raw"
}

# ─────────────────────────────────────────────────────────────
# PLE header re-stamp (idempotent, pure struct)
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
    print(f"ERROR: header does not fit in alignment window "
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

    install_system_deps
    prepare_repos
    setup_venv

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
        local trunk="$WORKDIR/trunk40.gguf"
        run_qwen4_split "$gguf_input" "$trunk"
        pack_input="$trunk"
    fi

    local pack_dir="$OUT_DIR/pack"
    run_iq_pack "$pack_input" "$pack_dir"

    if [[ "$PLE_RESTAMP" -eq 1 ]]; then
        restamp_ple "$gguf_input" "$OUT_DIR/ple-stamped.gguf"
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
}

# ─────────────────────────────────────────────────────────────
# Prompt helpers
# ─────────────────────────────────────────────────────────────
prompt_yn() {
    local prompt="$1"
    local default="${2:-y}"
    local answer=""
    if [[ "$default" == "y" ]]; then
        if ! read -r -p "$prompt [Y/n]: " answer; then return 1; fi
        answer="${answer:-y}"
    else
        if ! read -r -p "$prompt [y/N]: " answer; then return 1; fi
        answer="${answer:-n}"
    fi
    case "${answer,,}" in
        y|yes) return 0 ;;
        *)     return 1 ;;
    esac
}

# ─────────────────────────────────────────────────────────────
# Wizard: main menu (Approach C)
# ─────────────────────────────────────────────────────────────
wizard_main() {
    while true; do
        clear || true
        echo ""
        echo "${C_BOLD}─────────────────────────────────────────────────${C_NC}"
        echo "${C_BOLD} gguf2strata — Interactive Mode${C_NC}"
        echo "${C_BOLD}─────────────────────────────────────────────────${C_NC}"
        echo " What would you like to do today?"
        echo ""
        echo "  ${C_GREEN}[1]${C_NC} Package a model (full pipeline)"
        echo "  ${C_GREEN}[2]${C_NC} Just fix a PLE GGUF"
        echo "  ${C_GREEN}[3]${C_NC} Just split a Qwen4 GGUF"
        echo "  ${C_GREEN}[4]${C_NC} Generate a profile from a trace"
        echo "  ${C_GREEN}[5]${C_NC} Advanced / individual steps"
        echo "  ${C_GREEN}[0]${C_NC} Exit"
        echo "${C_BOLD}─────────────────────────────────────────────────${C_NC}"
        local choice=""
        if ! read -r -p "Choice > " choice; then echo ""; return 0; fi
        case "$choice" in
            1) wizard_full_pipeline ;;
            2) wizard_ple_only ;;
            3) wizard_qwen4_only ;;
            4) wizard_profile_only ;;
            5) wizard_advanced ;;
            0|q|Q) return 0 ;;
            *) echo "Invalid choice."; sleep 1 ;;
        esac
    done
}

# ─────────────────────────────────────────────────────────────
# Wizard: full pipeline
# ─────────────────────────────────────────────────────────────
wizard_full_pipeline() {
    MODEL_PATH=""; OUT_DIR=""
    COMPAT_BF16=1; PLE_RESTAMP=0; QWEN4=0
    MAKE_PROFILE=0; TRACE_FILE=""
    MTP=0; MTP_PATH=""
    METADATA_OK=0; SUGGEST_QWEN4=0; SUGGEST_PLE=0; SUGGEST_MTP=0

    local total=4
    local source_type=""

    # Step 1 — Source
    clear || true
    echo ""
    echo "${C_BOLD}═══ Full packaging pipeline ═══${C_NC}"
    echo ""
    echo "${C_BOLD}Step 1/$total — Source${C_NC}"
    echo ""
    echo "  What are you packaging?"
    echo "    [1] Hugging Face model directory (will be converted to GGUF)"
    echo "    [2] Existing GGUF file"
    echo "    [B] Back to main menu"
    echo ""
    local choice=""
    if ! read -r -p "Choice > " choice; then return; fi
    case "$choice" in
        1) source_type="hf" ;;
        2) source_type="gguf" ;;
        b|B) return ;;
        *) echo "Invalid choice."; sleep 1; wizard_full_pipeline; return ;;
    esac

    # Step 2 — Paths
    clear || true
    echo "${C_BOLD}Step 2/$total — Paths${C_NC}"
    echo ""
    if [[
