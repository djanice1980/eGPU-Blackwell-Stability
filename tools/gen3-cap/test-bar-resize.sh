#!/usr/bin/env bash
# Test harness for nvidia-egpu-bar-resize: a fake sysfs tree shaped like the Z13 + Core X V2,
# plus a stand-in for how the kernel reacts to the three sysfs writes (remove, resize, rescan).
# Needs no root and touches nothing outside its work folder.
#   bash test-bar-resize.sh [path to nvidia-egpu-bar-resize] [work dir]
# Defaults: the helper beside this file, and a new folder from mktemp.
HELPER=$(readlink -f "${1:-$(dirname "${BASH_SOURCE[0]}")/nvidia-egpu-bar-resize}")
WORK=$(readlink -f "${2:-$(mktemp -d)}")
GPU_BDF=0000:63:00.0
SIBS="0000:62:01.0 0000:62:02.0 0000:62:03.0"
declare -A SIB_WIN=( [0000:62:01.0]="$((0x5812000000)) $((0x62b1ffffff))"
                     [0000:62:02.0]="$((0x62b2000000)) $((0x6d51ffffff))"
                     [0000:62:03.0]="$((0x6d52000000)) $((0x77f1ffffff))" )
pass=0; fail=0

mkcfg() {   # file base limit (decimal); base > limit writes a closed window
    local f=$1 base=$2 limit=$3 bw lw bu lu
    if [ "$base" -gt "$limit" ]; then bw=$((0xfff0)); lw=0; bu=0; lu=0
    else bw=$(( ((base >> 16) & 0xfff0) | 1 )); lw=$(( ((limit >> 16) & 0xfff0) | 1 )); bu=$((base >> 32)); lu=$((limit >> 32)); fi
    {   head -c 36 /dev/zero
        printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $((bw & 255)) $((bw >> 8)) $((lw & 255)) $((lw >> 8)))"
        printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $((bu & 255)) $(((bu >> 8) & 255)) $(((bu >> 16) & 255)) $(((bu >> 24) & 255)))"
        printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $((lu & 255)) $(((lu >> 8) & 255)) $(((lu >> 16) & 255)) $(((lu >> 24) & 255)))"
        head -c 16 /dev/zero
    } > "$f"
}
mkdev() {   # parent-dir bdf class vendor
    mkdir -p "$1/$2"; echo "$3" > "$1/$2/class"; echo "$4" > "$1/$2/vendor"
    : > "$1/$2/remove"; : > "$1/$2/rescan"
    ln -sfn "$1/$2" "$SYS/bus/pci/devices/$2"
}
gpu_res() { # b1 start, b1 end, b3 start, b3 end (decimal)
    local d; d=$(readlink -f "$SYS/bus/pci/devices/$GPU_BDF")
    {   echo "0x00000000a4000000 0x00000000a7ffffff 0x0000000000040200"
        printf '0x%016x 0x%016x 0x000000000014220c\n' "$1" "$2"
        echo "0x0000000000000000 0x0000000000000000 0x0000000000000000"
        printf '0x%016x 0x%016x 0x000000000014220c\n' "$3" "$4"
        echo "0x0000000000000000 0x0000000000000000 0x0000000000000000"
        echo "0x0000000000007000 0x000000000000707f 0x0000000000040101"
        echo "0x00000000a8080000 0x00000000a80fffff 0x0000000000046200"
    } > "$d/resource"
}
mktree() {  # uses TREE_BAR1_MB, TREE_DRIVER, TREE_CHILD_ON
    local R="$SYS/devices/pci0000:00" s=$((0x5800000000)) mb=${TREE_BAR1_MB:-256} e3 p
    mkdir -p "$SYS/bus/pci/devices" "$R"; : > "$SYS/bus/pci/rescan"
    e3=$(( s + (mb << 20) + (32 << 20) - 1 ))
    mkdev "$R" 0000:00:01.2 0x060400 0x1022;               mkcfg "$R/0000:00:01.2/config" "$s" $((0x77ffffffff))
    local UP="$R/0000:00:01.2"
    mkdev "$UP" 0000:61:00.0 0x060400 0x8086;              mkcfg "$UP/0000:61:00.0/config" "$s" $((0x77f1ffffff))
    local SW="$UP/0000:61:00.0"
    mkdev "$SW" 0000:62:00.0 0x060400 0x8086;              mkcfg "$SW/0000:62:00.0/config" "$s" "$e3"
    for p in $SIBS; do mkdev "$SW" "$p" 0x060400 0x8086;   mkcfg "$SW/$p/config" ${SIB_WIN[$p]}; done
    local GP="$SW/0000:62:00.0"
    mkdev "$GP" "$GPU_BDF" 0x030000 0x10de; echo 0000000000007fc0 > "$GP/$GPU_BDF/resource1_resize"
    mkdev "$GP" 0000:63:00.1 0x040300 0x10de
    gpu_res "$s" $(( s + (mb << 20) - 1 )) $(( s + (mb << 20) )) "$e3"
    if [ -n "${TREE_DRIVER:-}" ]; then mkdir -p "$SYS/bus/pci/drivers/$TREE_DRIVER"; ln -sfn "$SYS/bus/pci/drivers/$TREE_DRIVER" "$GP/$GPU_BDF/driver"; fi
    if [ -n "${TREE_CHILD_ON:-}" ]; then mkdev "$SW/$TREE_CHILD_ON" 0000:83:00.0 0x0c0330 0x8086; fi
}
sim_fail() { SYSW_ERR="printf: write error: No space left on device"; [ "${SIM_UNASSIGN:-0}" = 1 ] && gpu_res 0 0 0 0; return 1; }
sim_rescan() {  # mode: closed | stale | none
    local SW p; SW=$(readlink -f "$SYS/bus/pci/devices/0000:61:00.0")
    [ "$1" = none ] && return 0
    for p in $SIBS; do
        [ -e "$SYS/bus/pci/devices/$p" ] && continue
        mkdev "$SW" "$p" 0x060400 0x8086
        if [ "$1" = stale ]; then mkcfg "$SW/$p/config" ${SIB_WIN[$p]}; else mkcfg "$SW/$p/config" 1 0; fi
    done
}
# Stand-in for the kernel. Installed over the helper's sysw after sourcing it.
sim_sysw() {
    SYSW_ERR=""; local f=$1 v=$2 bdf p
    echo "${f#"$SYS"/} <- $v" >> "$OUT/writes"
    case "$f" in
    */remove)
        bdf=$(basename "$(dirname "$f")")
        rm -rf "$(readlink -f "$SYS/bus/pci/devices/$bdf")"; rm -f "$SYS/bus/pci/devices/$bdf" ;;
    */resource1_resize)
        [ "${SIM_ABORT_ON_RESIZE:-0}" = 1 ] && exit 7
        local mb=$(( 1 << v )) s=$((0x5800000000)) e3
        for p in $SIBS; do [ -e "$SYS/bus/pci/devices/$p" ] && { sim_fail; return 1; }; done
        [ "$mb" -le "${SIM_MAX_MB:-16384}" ] || { sim_fail; return 1; }
        e3=$(( s + (mb << 20) + (32 << 20) - 1 ))
        gpu_res "$s" $(( s + (mb << 20) - 1 )) $(( s + (mb << 20) )) "$e3"
        if [ "${SIM_NO_BRIDGE_UPDATE:-0}" != 1 ]; then
            for p in 0000:62:00.0 0000:61:00.0; do mkcfg "$(readlink -f "$SYS/bus/pci/devices/$p")/config" "$s" "$e3"; done
        fi ;;
    */bus/pci/rescan)        sim_rescan "${SIM_RESCAN_ALL:-closed}" ;;
    */rescan)                sim_rescan "${SIM_RESCAN_DEV:-closed}" ;;
    esac
    return 0
}

# t <name> <want rc> <want state> <want BAR1 MiB> <want writes, comma list> [VAR=value ...]
t() {
    local name=$1 wrc=$2 wstate=$3 wmb=$4 wwrites=$5; shift 5
    OUT="$WORK/$name"; rm -rf "$OUT"; mkdir -p "$OUT"; : > "$OUT/writes"; : > "$OUT/log"
    (
        for kv in "$@"; do export "$kv"; done
        export SYS="$OUT/sys"; : "${REBAR:=on}"; export REBAR
        mktree
        # shellcheck disable=SC1090
        source "$HELPER"
        log() { echo "$*" >> "$OUT/log"; }
        am_root() { [ "${SIM_ROOT:-1}" = 1 ]; }
        sysw() { sim_sysw "$@"; }
        sleep() { :; }                       # the waits are for a real bus
        trap on_exit EXIT
        main "$GPU_BDF"; rc=$?
        echo "$STATE $(res_mb "$GPU_BDF" 1)" > "$OUT/state"
        exit "$rc"
    ) > "$OUT/stdout" 2>&1
    local rc=$? state mb writes
    if [ -e "$OUT/state" ]; then read -r state mb < "$OUT/state"; else state="-"; mb="-"; fi
    writes=$(sed -E 's#^bus/pci/devices/##; s# <- #=#' "$OUT/writes" | paste -sd, -)
    if [ "$rc" = "$wrc" ] && { [ "$wstate" = "-" ] || [ "$state" = "$wstate" ]; } && { [ "$wmb" = "-" ] || [ "$mb" = "$wmb" ]; } && [ "$writes" = "$wwrites" ]; then
        pass=$((pass + 1)); echo "PASS $name"
    else
        fail=$((fail + 1)); echo "FAIL $name: rc=$rc (want $wrc) state=$state (want $wstate) bar1=$mb (want $wmb)"
        echo "     writes: $writes"; echo "     want:   $wwrites"; sed 's/^/     log: /' "$OUT/log"; sed 's/^/     out: /' "$OUT/stdout"
    fi
}

RM3="0000:62:01.0/remove=1,0000:62:02.0/remove=1,0000:62:03.0/remove=1"
RZ="$GPU_BDF/resource1_resize"; RS="0000:62:00.0/rescan=1"; RSALL="bus/pci/rescan=1"
ALLSIZES="$RZ=14,$RZ=13,$RZ=12,$RZ=11,$RZ=10,$RZ=9"

t happy_path            0 verified 16384 "$RM3,$RZ=14,$RS"
t already_largest       0 clean    16384 ""                                   TREE_BAR1_MB=16384
t switch_off            0 clean    256   ""                                   REBAR=off
t driver_bound          0 clean    256   ""                                   TREE_DRIVER=nvidia
t not_root              1 clean    256   ""                                   SIM_ROOT=0
t sibling_in_use        0 verified 256   "0000:62:01.0/remove=1,0000:62:03.0/remove=1,$ALLSIZES,$RS" TREE_CHILD_ON=0000:62:02.0
t steps_down_to_8g      0 verified 8192  "$RM3,$RZ=14,$RZ=13,$RS"             SIM_MAX_MB=8192
t stale_windows_return  2 changed  16384 "$RM3,$RZ=14,$RS,$RSALL"             SIM_RESCAN_DEV=stale SIM_RESCAN_ALL=stale
t ports_never_return    2 changed  16384 "$RM3,$RZ=14,$RS,$RSALL"             SIM_RESCAN_DEV=none SIM_RESCAN_ALL=none
t ports_return_2nd_scan 0 verified 16384 "$RM3,$RZ=14,$RS,$RSALL"             SIM_RESCAN_DEV=none
t bar_left_unassigned   2 changed  0     "$RM3,$ALLSIZES,$RS,$RSALL"          SIM_MAX_MB=0 SIM_UNASSIGN=1
t bridge_not_updated    2 changed  16384 "$RM3,$RZ=14,$RS,$RSALL"             SIM_NO_BRIDGE_UPDATE=1
t abort_mid_way         2 -        -     "$RM3,$RZ=14"                        SIM_ABORT_ON_RESIZE=1

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
