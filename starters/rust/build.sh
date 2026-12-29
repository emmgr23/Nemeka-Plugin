#!/bin/sh
# Builds the program where the manifest looks for it.
set -e
cd "$(dirname "$0")"
cargo build --release
mkdir -p server
cp target/release/my-plugin server/my-plugin
