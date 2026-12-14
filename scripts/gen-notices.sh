#!/bin/sh
# Regenerates App/Resources/ThirdPartyNotices.txt, the license notices of every library built into Meeting Recorder,
# from Cargo.lock, the crates' own packages and core/notices.
# `scripts/gen-notices.sh --check` changes nothing and fails when the file is out of date (scripts/test.sh runs it).
# `scripts/gen-notices.sh --covers <binary>` fails when the binary holds code from a crate the file does not list.
set -eu
cd "$(dirname "$0")/../core"
exec cargo run --quiet --release --bin gen_notices -- "$@"
