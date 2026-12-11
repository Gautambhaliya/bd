#!/usr/bin/env bash
# Reliable Python data-engineering library installer for Ubuntu / WSL.
# Creates an isolated virtual environment and safely retries failed pip installs.
set -Eeuo pipefail

BASE_DIR="${HOME}/bigdata-stack"
VENV_DIR="${BASE_DIR}/venv"
LOG_DIR="${BASE_DIR}/logs"
LOG_FILE="${LOG_DIR}/python-libraries-install.log"
PYTHON_BIN=""
MAX_RETRIES=5

mkdir -p "$BASE_DIR" "$LOG_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

log() { echo -e "\n[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
fail() { log "ERROR: $*"; log "Check log: $LOG_FILE"; exit 1; }

retry() {
  local description="$1"; shift
  local attempt=1
  until "$@"; do
    if (( attempt >= MAX_RETRIES )); then
      fail "$description failed after $MAX_RETRIES attempts."
    fi
    log "$description failed (attempt $attempt/$MAX_RETRIES). Retrying in $((attempt * 3)) seconds..."
    sleep $((attempt * 3))
    attempt=$((attempt + 1))
  done
}

log "Python Data Engineering Libraries Installer"

# Find a usable Python 3 interpreter.
for candidate in python3.12 python3.11 python3; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import sys; raise SystemExit(sys.version_info < (3, 10))'; then
    PYTHON_BIN="$(command -v "$candidate")"
    break
  fi
done
[[ -n "$PYTHON_BIN" ]] || fail "Python 3.10+ not found. Install it first (Ubuntu: sudo apt install python3 python3-venv python3-pip)."
log "Using Python: $PYTHON_BIN"
"$PYTHON_BIN" --version

# Ensure venv support exists; do not modify system Python packages.
if ! "$PYTHON_BIN" -m venv --help >/dev/null 2>&1; then
  log "venv support appears missing. Installing Ubuntu venv/pip packages..."
  command -v sudo >/dev/null 2>&1 || fail "sudo is required to install python3-venv and python3-pip."
  retry "apt metadata update" sudo apt-get update
  retry "Python venv packages" sudo apt-get install -y python3-venv python3-pip
fi

if [[ ! -x "$VENV_DIR/bin/python" ]]; then
  log "Creating virtual environment at $VENV_DIR"
  retry "Virtual environment creation" "$PYTHON_BIN" -m venv "$VENV_DIR"
else
  log "Using existing virtual environment: $VENV_DIR"
fi

VENV_PY="$VENV_DIR/bin/python"
PIP=("$VENV_PY" -m pip)

log "Upgrading pip, setuptools and wheel..."
retry "pip tooling upgrade" "${PIP[@]}" install --upgrade --retries 5 --timeout 30 pip setuptools wheel

# Third-party packages only. Standard-library modules are listed separately below.
PACKAGES=(
  pandas
  numpy
  matplotlib
  seaborn
  pyspark
  kafka-python
  fastavro
  pyarrow
  pyorc
)

log "Installing third-party packages (each install has retries)..."
for package in "${PACKAGES[@]}"; do
  log "Installing $package"
  retry "Installing $package" "${PIP[@]}" install --retries 5 --timeout 60 "$package"
done

log "Verifying imports..."
"$VENV_PY" - <<'PY'
import importlib
import sys

modules = {
    "pandas": "pandas",
    "numpy": "numpy",
    "matplotlib": "matplotlib",
    "seaborn": "seaborn",
    "pyspark": "pyspark",
    "kafka-python": "kafka",
    "fastavro": "fastavro",
    "pyarrow": "pyarrow",
    "pyorc": "pyorc",
}
failed = []
for package, module in modules.items():
    try:
        loaded = importlib.import_module(module)
        version = getattr(loaded, "__version__", "installed")
        print(f"[OK] {package}: {version}")
    except Exception as exc:
        failed.append((package, repr(exc)))
        print(f"[FAIL] {package}: {exc}")

print("\nPython:", sys.version.split()[0])
if failed:
    raise SystemExit("Import verification failed: " + "; ".join(f"{p}: {e}" for p, e in failed))
PY

log "Standard-library modules (no pip installation required):"
echo "os, shutil, random, re, json, csv, time, collections, statistics, datetime, pathlib"

log "SUCCESS: All requested third-party libraries installed and import-verified."
echo
echo "Activate this environment in each new terminal with:"
echo "  source \"$VENV_DIR/bin/activate\""
echo
echo "Then run Python / Jupyter / scripts from this activated environment."
echo "Install log: $LOG_FILE"
