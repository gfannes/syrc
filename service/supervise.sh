#!/bin/sh
set -eu

if [ "$#" -lt 3 ] || [ "$#" -gt 6 ]; then
    echo "Usage: $0 SOURCE_DIR STATE_DIR ZIG_EXE [PORT] [BIND_ADDRESS] [GIT_EXE]" >&2
    exit 2
fi

source_dir=$1
state_dir=$2
zig=$3
port=${4:-1357}
address=${5:-127.0.0.1}
git=${6:-git}
stage="$state_dir/build"
server="$state_dir/bin/syrc"

export GIT_TERMINAL_PROMPT=0
export ZIG_GLOBAL_CACHE_DIR="$state_dir/zig-cache"
mkdir -p "$state_dir/bin" "$state_dir/work" "$state_dir/store"

build_server() {
    (cd "$source_dir" && "$zig" build --prefix "$stage" -Doptimize=ReleaseSafe) &&
        mv -f "$stage/bin/syrc" "$server"
}

update_source() {
    changes=$("$git" -C "$source_dir" status --porcelain --untracked-files=no) || return 1
    if [ -n "$changes" ]; then
        echo "SYRC update skipped because the source checkout has tracked changes." >&2
        return 1
    fi
    "$git" -C "$source_dir" pull --ff-only --no-rebase
}

if [ ! -x "$server" ]; then
    build_server
fi

cd "$state_dir/work"
while :; do
    # A nonzero exit goes to the service manager for a restart without an update.
    "$server" --mode server --allow-stop --ip "$address" --port "$port" \
        --base "$state_dir/work" --store "$state_dir/store"

    echo "SYRC accepted a stop request. Updating and rebuilding."
    if update_source && build_server; then
        echo "SYRC build installed."
    else
        echo "SYRC update failed. Restarting the previous executable." >&2
    fi
done
