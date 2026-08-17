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
# West workspace lives OUTSIDE the repo tree scanned as a Zephyr module.
# (If zephyr/zmk were cloned into the repo root, the repo's zephyr/module.yml
# dir would collide with the Zephyr clone and Kconfig recurses.)
WS="$REPO_DIR/.workspace"
VENV="$REPO_DIR/.venv"
FIRMWARE_DIR="$REPO_DIR/firmware"
# Default; overridden by the version Zephyr itself declares (SDK_VERSION file)
SDK_VERSION="0.17.0"
sdk_version() {
    if [ -f "$WS/zephyr/SDK_VERSION" ]; then
        cat "$WS/zephyr/SDK_VERSION"
    else
        echo "$SDK_VERSION"
    fi
}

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
gen_manifest() {
    # Copy config/west.yml into the workspace manifest repo, rewriting
    # self.path so the workspace root becomes the west topdir.
    mkdir -p "$WS/manifest"
    python3 - "$REPO_DIR/config/west.yml" "$WS/manifest/west.yml" <<'EOF'
import sys, yaml
m = yaml.safe_load(open(sys.argv[1]))
m["manifest"]["self"] = {"path": "manifest"}
yaml.safe_dump(m, open(sys.argv[2], "w"), sort_keys=False)
EOF
}

migrate_old_workspace() {
    # Earlier versions initialized west at the repo root; move those clones
    # into $WS instead of re-downloading ~2 GB.
    rm -rf "$REPO_DIR/.west" "$REPO_DIR/build"
    local d
    for d in zmk zephyr modules tools bootloader hammerbeam-slideshow \
             prospector-zmk-module zmk-dongle-display zmk-pmw3610-driver; do
        if [ -d "$REPO_DIR/$d/.git" ] && [ ! -e "$WS/$d" ]; then
            echo ">> migrating $d into .workspace/"
            mkdir -p "$WS"
            mv "$REPO_DIR/$d" "$WS/$d"
        fi
    done
    # restore the repo's own zephyr/module.yml clobbered by the old layout
    if [ ! -f "$REPO_DIR/zephyr/module.yml" ]; then
        git -C "$REPO_DIR" checkout -- zephyr/ 2>/dev/null || true
    fi
    # the moved zephyr clone must not carry our module.yml
    rm -f "$WS/zephyr/module.yml"
}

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
    migrate_old_workspace
    gen_manifest
    if [ ! -d "$WS/.west" ]; then
        echo ">> west init (workspace: .workspace/)"
        (cd "$WS" && west init -l manifest)
    fi
    echo ">> west update (first run downloads ~2 GB: zephyr + zmk + modules)"
    (cd "$WS" && west update && west zephyr-export)
    uv pip install --python "$VENV/bin/python" -q \
        -r "$WS/zephyr/scripts/requirements-base.txt" protobuf grpcio-tools
    command -v protoc >/dev/null || \
        echo "warning: protoc not found - ZMK Studio targets need it (dnf/apt install protobuf-compiler)" >&2

    local ver sdk_dir
    ver="$(sdk_version)"
    sdk_dir="$HOME/zephyr-sdk-$ver"
    if [ "${1:-}" = "--sdk" ] && [ ! -d "$sdk_dir" ]; then
        echo ">> downloading Zephyr SDK $ver (minimal + ARM toolchain)"
        local base="https://github.com/zephyrproject-rtos/sdk-ng/releases/download/v$ver"
        local tar="zephyr-sdk-${ver}_linux-x86_64_minimal.tar.xz"
        curl -fL --retry 3 -o "/tmp/$tar" "$base/$tar"
        tar -xf "/tmp/$tar" -C "$HOME" && rm -f "/tmp/$tar"
        "$sdk_dir/setup.sh" -t arm-zephyr-eabi -h -c
    fi
    echo ">> setup complete"
}

env_check() {
    [ -d "$WS/.west" ] || die "workspace not initialized - run: scripts/build.sh setup"
    if [ "$REPO_DIR/config/west.yml" -nt "$WS/manifest/west.yml" ]; then
        echo "warning: config/west.yml changed since last setup - run: scripts/build.sh setup" >&2
    fi
    [ -d "$VENV" ] || die "venv missing - run: scripts/build.sh setup"
    # shellcheck source=/dev/null
    source "$VENV/bin/activate"
    if [ -z "${ZEPHYR_SDK_INSTALL_DIR:-}" ]; then
        local want="$HOME/zephyr-sdk-$(sdk_version)"
        if [ -d "$want" ]; then export ZEPHYR_SDK_INSTALL_DIR="$want"
        else
            local found
            found=$(ls -d "$HOME"/zephyr-sdk-* 2>/dev/null | sort -V | tail -1 || true)
            [ -n "$found" ] || die "Zephyr SDK not found - run: scripts/build.sh setup --sdk"
            echo "warning: using $found; zephyr declares $(sdk_version) - if the build breaks, run: scripts/build.sh setup --sdk" >&2
            export ZEPHYR_SDK_INSTALL_DIR="$found"
        fi
    fi
}

# ------------------------------------------------------------------ build ----
build_one() {
    local name="$1" board="$2" shield="$3" snippet="$4" cmake_args="$5"
    local build_dir="$WS/build/$name"
    echo
    echo "==== building $name (board: $board${shield:+, shield: $shield}) ===="
    local cmd=(west build -s "$WS/zmk/app" -d "$build_dir" -b "$board" -p auto)
    [ -n "$snippet" ] && cmd+=(-S "$snippet")
    cmd+=(-- "-DZMK_CONFIG=$REPO_DIR/config" "-DZMK_EXTRA_MODULES=$REPO_DIR")
    [ -n "$shield" ] && cmd+=("-DSHIELD=$shield")
    # shellcheck disable=SC2086
    [ -n "$cmake_args" ] && cmd+=($cmake_args)
    (cd "$WS" && "${cmd[@]}")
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
