#!/usr/bin/env bash
set -e
echo "=== Game Bub Neo Geo MVS Core Builder ==="
if ! command -v vivado &> /dev/null; then
    source /tools/Xilinx/2026.1/Vivado/settings64.sh
fi
echo "[1/1] Synthesizing & Building Bitstream for gamebub_rev4..."
JAVA_OPTS="-Xmx2g" ./mill -i --no-build-lock root.buildCore --target gamebub_rev4
echo "Done! Copy out/root/buildCore.dest/MvsCore-gamebub_rev4.bit into release/yank.MVS/"
