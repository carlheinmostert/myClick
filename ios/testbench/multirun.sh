#!/bin/bash
# Run the bench K times per mode (OFF / YuNet ON) to characterise CoreML nondeterminism
# and get stable per-face stats. Records run timestamps to /tmp/bench_off_runs.txt and
# /tmp/bench_on_runs.txt.
set -e
cd "$(dirname "$0")/runner"
K=${1:-5}
: > /tmp/bench_off_runs.txt
: > /tmp/bench_on_runs.txt
for i in $(seq 1 "$K"); do
  unset MYCLICK_YUNET
  swift run TestBenchRunner .. >/dev/null 2>&1
  python3 -c "import json;print(json.load(open('../runs/index.json'))['runs'][-1])" >> /tmp/bench_off_runs.txt
  echo "OFF run $i done"
done
for i in $(seq 1 "$K"); do
  MYCLICK_YUNET=1 swift run TestBenchRunner .. >/dev/null 2>&1
  python3 -c "import json;print(json.load(open('../runs/index.json'))['runs'][-1])" >> /tmp/bench_on_runs.txt
  echo "ON run $i done"
done
echo "ALL DONE"
echo "OFF runs:"; cat /tmp/bench_off_runs.txt
echo "ON runs:"; cat /tmp/bench_on_runs.txt
