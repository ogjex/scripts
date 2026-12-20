#!/bin/bash
# Usage: ./cputest.sh [threads] [minutes]
# 2 threads ≈ 50% load, 4 threads = 100% on cpu
THREADS=${1:-2}
MINS=${2:-10}

for i in $(seq "$THREADS"); do
  yes > /dev/null &
done

MAX=0
for n in $(seq $((MINS * 12))); do
  T=0
  for f in /sys/class/hwmon/hwmon*/temp*_input /sys/class/thermal/thermal_zone*/temp; do
    [ -f "$f" ] || continue
    V=$(cat "$f")
    if [ "$V" -gt "$T" ]; then T=$V; fi
  done
  T=$((T / 1000))
  if [ $T -gt $MAX ]; then MAX=$T; fi
  echo "$(date +%T)  ${T} C"
  sleep 5
done

pkill yes
echo "Done. Max: ${MAX} C"
