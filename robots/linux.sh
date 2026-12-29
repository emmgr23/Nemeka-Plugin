#!/bin/sh
# What the locked space needs on the machines of GitHub.
set -e
command -v bwrap > /dev/null || { sudo apt-get update -q > /dev/null && sudo apt-get install -y -q bubblewrap > /dev/null; }
sudo sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0 || true
bwrap --unshare-all --ro-bind / / true
