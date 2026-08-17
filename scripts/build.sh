#!/usr/bin/env bash
# Local ZMK firmware builder for this combined config repo.
# Usage:
#   scripts/build.sh              interactive keyboard selection
#   scripts/build.sh list         show all build targets
#   scripts/build.sh setup        init west workspace + python deps (first run)
#   scripts/build.sh setup --sdk  also download the Zephyr SDK (ARM toolchain)
#   scripts/build.sh <kb> [...]   build: charybdis | flake | corne | sofle | reset | all
#
# Artifacts land in firmware/<name>.uf2
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV="$REPO_DIR/.venv"
FIRMWARE_DIR="$REPO_DIR/firmware"
SDK_VERSION="0.17.2"
SDK_DIR="$HOME/zephyr-sdk-$SDK_VERSION"

die() { echo "error: $*" >&2; exit 1; }

# ---------------------------------------------------------------- targets ----
# Parse build.yaml into TSV: keyboard, name, board, shield, snippet, cmake-args
targets() {
    python3 - "$REPO_DIR/build.yaml" <<'EOF'
import sys, yaml

def keyboard(shield):
    s = (shield or "").split()[0] if shield else ""
    for prefix, kb in [("charybdis", "charybdis"), ("anywhy_flake", "flake"),
                       ("eyeslash_corne", "corne"), ("eyelash_sofle", "sofle"),
                       ("settings_reset", "reset")]:
        if s.startswith(prefix):
            return kb
    return "other"

for e in yaml.safe_load(open(sys.argv[1]))["include"]:
    shield = e.get("shield", "")
    name = e.get("artifact-name") or (shield.split()[0] if shield else e["board"])
    print("\t".join([keyboard(shield), name, e["board"], shield,
                     e.get("snippet", ""), e.get("cmake-args", "")]))
EOF
}

# ------------------------------------------------------------------ setup ----
setup() {
    command -v uv >/dev/null || die "uv is required (https://docs.astral.sh/uv/)"
    if [ ! -d "$VENV" ]; then
        echo ">> creating venv"
        uv venv "$VENV"
    fi
    # shellcheck source=/dev/null
    source "$VENV/bin/activate"
    echo ">> installing west + build deps"
    uv pip install --python "$VENV/bin/python" -q west
    if [ ! -d "$REPO_DIR/.west" ]; then
        echo ">> west init (manifest: config/west.yml)"
        (cd "$REPO_DIR" && west init -l config)
    fi
    echo ">> west update (first run downloads ~2 GB: zephyr + zmk + modules)"
    (cd "$REPO_DIR" && west update && west zephyr-export)
    uv pip install --python "$VENV/bin/python" -q \
        -r "$REPO_DIR/zephyr/scripts/requirements-base.txt"

    if [ "${1:-}" = "--sdk" ] && [ ! -d "$SDK_DIR" ]; then
        echo ">> downloading Zephyr SDK $SDK_VERSION (minimal + ARM toolchain)"
        local base="https://github.com/zephyrproject-rtos/sdk-ng/releases/download/v$SDK_VERSION"
        local tar="zephyr-sdk-${SDK_VERSION}_linux-x86_64_minimal.tar.xz"
        curl -fL --retry 3 -o "/tmp/$tar" "$base/$tar"
        tar -xf "/tmp/$tar" -C "$HOME" && rm -f "/tmp/$tar"
        "$SDK_DIR/setup.sh" -t arm-zephyr-eabi -h -c
    fi
    echo ">> setup complete"
}

env_check() {
    [ -d "$REPO_DIR/.west" ] || die "workspace not initialized - run: scripts/build.sh setup"
    [ -d "$VENV" ] || die "venv missing - run: scripts/build.sh setup"
    # shellcheck source=/dev/null
    source "$VENV/bin/activate"
    if [ -z "${ZEPHYR_SDK_INSTALL_DIR:-}" ]; then
        if [ -d "$SDK_DIR" ]; then export ZEPHYR_SDK_INSTALL_DIR="$SDK_DIR"
        else
            local found
            found=$(ls -d "$HOME"/zephyr-sdk-* 2>/dev/null | sort -V | tail -1 || true)
            [ -n "$found" ] || die "Zephyr SDK not found - run: scripts/build.sh setup --sdk"
            export ZEPHYR_SDK_INSTALL_DIR="$found"
        fi
    fi
}

# ------------------------------------------------------------------ build ----
build_one() {
    local name="$1" board="$2" shield="$3" snippet="$4" cmake_args="$5"
    local build_dir="$REPO_DIR/build/$name"
    echo
    echo "==== building $name (board: $board${shield:+, shield: $shield}) ===="
    local cmd=(west build -s "$REPO_DIR/zmk/app" -d "$build_dir" -b "$board" -p auto)
    [ -n "$snippet" ] && cmd+=(-S "$snippet")
    cmd+=(-- "-DZMK_CONFIG=$REPO_DIR/config" "-DZMK_EXTRA_MODULES=$REPO_DIR")
    [ -n "$shield" ] && cmd+=("-DSHIELD=$shield")
    # shellcheck disable=SC2086
    [ -n "$cmake_args" ] && cmd+=($cmake_args)
    (cd "$REPO_DIR" && "${cmd[@]}")
    mkdir -p "$FIRMWARE_DIR"
    local out
    for out in uf2 bin hex; do
        if [ -f "$build_dir/zephyr/zmk.$out" ]; then
            cp "$build_dir/zephyr/zmk.$out" "$FIRMWARE_DIR/$name.$out"
            echo ">> firmware/$name.$out"
            return
        fi
    done
    die "no firmware artifact produced for $name"
}

build_kb() {
    local kb="$1" matched=0
    while IFS=$'\t' read -r t_kb name board shield snippet cmake_args; do
        if [ "$kb" = "all" ] || [ "$t_kb" = "$kb" ]; then
            build_one "$name" "$board" "$shield" "$snippet" "$cmake_args"
            matched=1
        fi
    done < <(targets)
    [ "$matched" = 1 ] || die "no targets matched '$kb' (see: scripts/build.sh list)"
}

# ------------------------------------------------------------------- main ----
case "${1:-}" in
    setup) shift; setup "$@" ;;
    list)
        printf "%-10s %-38s %-14s %s\n" KEYBOARD TARGET BOARD SHIELD
        targets | while IFS=$'\t' read -r kb name board shield _ _; do
            printf "%-10s %-38s %-14s %s\n" "$kb" "$name" "$board" "$shield"
        done
        ;;
    "")
        echo "Which keyboard do you want to build?"
        select kb in charybdis flake corne sofle reset all quit; do
            case "$kb" in
                quit) exit 0 ;;
                "") echo "invalid choice" ;;
                *) env_check; build_kb "$kb"; break ;;
            esac
        done
        ;;
    charybdis|flake|corne|sofle|reset|all)
        env_check
        for kb in "$@"; do build_kb "$kb"; done
        ;;
    *) die "unknown argument '$1' (use: setup | list | charybdis | flake | corne | sofle | reset | all)" ;;
esac
