#!/usr/bin/env bash
# Desktop soak for the eGPU link: a Vulkan window rendered on the NVIDIA card and shown by the
# desktop's KWin (which is kept off the card), with the link watched the whole time.
# Usage: soak.sh <seconds> <width> <height> <tag>
# Writes <tag>-*.csv/.log next to this script and prints a summary at the end.
set -uo pipefail
SECS=${1:-60}; W=${2:-1920}; H=${3:-1080}; TAG=${4:-run}
D=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
P="$D/$TAG"
DEVS="0000:00:01.2 0000:61:00.0 0000:62:00.0 0000:63:00.0"
gpu=$(vulkaninfo --summary 2>/dev/null | awk '/^GPU[0-9]+:/{g=substr($1,4)+0} /deviceName/ && /NVIDIA/{print g; exit}')
[ -n "$gpu" ] || { echo "no NVIDIA Vulkan device listed"; exit 1; }
start=$(date +%s); echo "start $(date '+%F %T')  ${W}x${H}  ${SECS}s  Vulkan GPU $gpu" | tee "$P-summary.txt"

aer() { for d in $DEVS; do s=/sys/bus/pci/devices/$d; [ -e $s ] || { printf '%s=gone ' "$d"; continue; }
          c=$(awk '$1=="TOTAL_ERR_COR"{print $2}' $s/aer_dev_correctable 2>/dev/null)
          n=$(awk '$1=="TOTAL_ERR_NONFATAL"{print $2}' $s/aer_dev_nonfatal 2>/dev/null)
          f=$(awk '$1=="TOTAL_ERR_FATAL"{print $2}' $s/aer_dev_fatal 2>/dev/null)
          printf '%s=%s/%s/%s ' "$d" "${c:-?}" "${n:-?}" "${f:-?}"; done; }
echo "AER before (cor/nonfatal/fatal): $(aer)" | tee -a "$P-summary.txt"

timeout $((SECS+5)) nvidia-smi --query-gpu=timestamp,pstate,power.draw,utilization.gpu,pcie.link.gen.current,pcie.link.width.current \
    --format=csv -lms 200 > "$P-gpu.csv" 2>/dev/null &
timeout $((SECS+5)) nvidia-smi dmon -s t -d 1 > "$P-pci.log" 2>/dev/null &
( while [ $(( $(date +%s) - start )) -lt $((SECS+3)) ]; do echo "$(date '+%T') $(aer)"; sleep 2; done ) > "$P-aer.log" &

timeout "$SECS" vkcube --gpu_number "$gpu" --width "$W" --height "$H" --suppress_popups > "$P-vkcube.log" 2>&1 &
cube=$!
sleep 6
onCard=$(nvidia-smi --query-compute-apps=name,used_memory --format=csv,noheader 2>/dev/null | tr '\n' ';')
echo "on the card 6 s in: ${onCard:-nothing}" | tee -a "$P-summary.txt"
wait $cube; rc=$?
sleep 4; wait 2>/dev/null
end=$(date +%s)

{
echo "vkcube exit $rc after $((end-start)) s (124 = ran the full time and was stopped by the timer)"
echo "AER after  (cor/nonfatal/fatal): $(aer)"
echo "AER lines that changed during the run: $(awk '{ $1=""; print }' "$P-aer.log" | sort -u | wc -l) distinct reading(s)"
awk -F', ' 'NR>1 && $5 ~ /^[0-9]/ {n++; g[$5" x"$6]++; split($3,a," "); p+=a[1]; if(a[1]>m)m=a[1]; ps[$2]++}
     END{printf "gpu samples %d; avg %.1f W, max %.1f W; link:", n, (n?p/n:0), m; for(k in g) printf " Gen%s=%d", k, g[k]; printf "; pstates:"; for(k in ps) printf " %s=%d", k, ps[k]; print ""}' "$P-gpu.csv"
awk '$1 ~ /^[0-9]+$/ {n++; rx+=$2; tx+=$3; if($3>mt)mt=$3} END{printf "PCIe traffic: avg rx %.0f MB/s, avg tx %.0f MB/s, max tx %d MB/s over %d s\n", (n?rx/n:0), (n?tx/n:0), mt, n}' "$P-pci.log"
echo "kernel since start: $(journalctl -k --no-pager --since "@$start" 2>/dev/null | grep -cE 'Link Down|fallen off the bus|Xid|Oops|BUG:|AER:|device disconnected') link/driver error line(s)"
journalctl -k --no-pager -o short-precise --since "@$start" 2>/dev/null | grep -E 'Link Down|fallen off the bus|Xid|Oops|BUG:|AER:|device disconnected' | head -8 | cut -c8-170
echo "taint: $(cat /proc/sys/kernel/tainted)"
} | tee -a "$P-summary.txt"
