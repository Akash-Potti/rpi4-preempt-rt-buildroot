#!/bin/sh
# Real-time verification & cyclictest benchmark for RPi4 PREEMPT_RT
# Usage:
#   rt-bench.sh            # 60s cyclictest on isolated cores 2,3 (no load)
#   rt-bench.sh --stress   # 60s cyclictest on cores 2,3 with stress-ng on cores 0,1
#   rt-bench.sh --stress 300

set -eu

MODE="${1:-idle}"
DURATION="${2:-60}"
STRESS_PID=""

cleanup() {
    if [ -n "$STRESS_PID" ] && kill -0 "$STRESS_PID" 2>/dev/null; then
        kill "$STRESS_PID" 2>/dev/null || true
        wait "$STRESS_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

echo "=== Kernel ==="
uname -a
echo "=== Boot cmdline ==="
cat /proc/cmdline
echo "=== Isolated CPUs ==="
cat /sys/devices/system/cpu/isolated || true
echo "=== CPU frequency governor ==="
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2>/dev/null | sort -u || true

if [ "$MODE" = "--stress" ]; then
    echo "=== Starting stress-ng load on housekeeping cores 0,1 ==="
    taskset -c 0,1 stress-ng --cpu 2 --vm 1 --vm-bytes 128M --io 2 --timeout "${DURATION}s" >/dev/null 2>&1 &
    STRESS_PID=$!
    sleep 1
fi

echo "=== Running cyclictest on isolated cores 2,3 for ${DURATION}s ==="
cyclictest \
    --mlockall \
    --threads=2 \
    --priority=90 \
    --interval=200 \
    --distance=0 \
    --affinity=2,3 \
    --duration="${DURATION}s" \
    --quiet
