#!/usr/bin/env bash
# System health monitor for Linux.
#
# Checks CPU usage, memory usage, disk usage of every mounted filesystem and the
# number of running processes against thresholds. Every check is printed to the
# console; anything over its threshold is also written to a log file as an ALERT.
#
# Exit code: 0 = all checks passed, 1 = at least one alert, 2 = bad arguments.
#
# Examples:
#   ./system_health.sh                          # one run with default thresholds
#   ./system_health.sh --cpu 90 --disk 85       # custom thresholds
#   ./system_health.sh --interval 60            # keep checking every 60 seconds
#   CPU_THRESHOLD=70 LOG_FILE=/var/log/health.log ./system_health.sh

set -euo pipefail

CPU_THRESHOLD=${CPU_THRESHOLD:-80}     # percent
MEM_THRESHOLD=${MEM_THRESHOLD:-80}     # percent
DISK_THRESHOLD=${DISK_THRESHOLD:-80}   # percent used, per filesystem
PROC_THRESHOLD=${PROC_THRESHOLD:-500}  # number of processes
LOG_FILE=${LOG_FILE:-./system_health.log}
INTERVAL=0                             # 0 means run once and exit

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]
  --cpu N        alert when CPU usage is above N percent (default $CPU_THRESHOLD)
  --mem N        alert when memory usage is above N percent (default $MEM_THRESHOLD)
  --disk N       alert when any filesystem is more than N percent full (default $DISK_THRESHOLD)
  --procs N      alert when more than N processes are running (default $PROC_THRESHOLD)
  --log FILE     file that alerts are appended to (default $LOG_FILE)
  --interval S   repeat the checks every S seconds instead of running once
  -h, --help     show this help
EOF
}

is_number() { [[ $1 =~ ^[0-9]+$ ]]; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cpu)      CPU_THRESHOLD=${2:-}; shift 2 ;;
        --mem)      MEM_THRESHOLD=${2:-}; shift 2 ;;
        --disk)     DISK_THRESHOLD=${2:-}; shift 2 ;;
        --procs)    PROC_THRESHOLD=${2:-}; shift 2 ;;
        --log)      LOG_FILE=${2:-}; shift 2 ;;
        --interval) INTERVAL=${2:-}; shift 2 ;;
        -h|--help)  usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

for value in "$CPU_THRESHOLD" "$MEM_THRESHOLD" "$DISK_THRESHOLD" "$PROC_THRESHOLD" "$INTERVAL"; do
    if ! is_number "$value"; then
        echo "Thresholds and interval must be whole numbers, got '$value'" >&2
        exit 2
    fi
done

timestamp() { date '+%Y-%m-%d %H:%M:%S'; }

info()  { echo "$(timestamp) [OK]    $*"; }
alert() {
    local line
    line="$(timestamp) [ALERT] $*"
    echo "$line"
    echo "$line" >> "$LOG_FILE"
}

# CPU usage over a one second window, from /proc/stat
cpu_usage() {
    local user nice system idle iowait irq softirq steal
    local idle1 total1 idle2 total2
    read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat
    idle1=$((idle + iowait))
    total1=$((user + nice + system + idle + iowait + irq + softirq + steal))
    sleep 1
    read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat
    idle2=$((idle + iowait))
    total2=$((user + nice + system + idle + iowait + irq + softirq + steal))
    local total=$((total2 - total1)) idle_delta=$((idle2 - idle1))
    if (( total <= 0 )); then
        echo 0
    else
        echo $(( (100 * (total - idle_delta)) / total ))
    fi
}

# Memory in use, counting cache that can be freed as available (MemAvailable)
mem_usage() {
    awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {if (t > 0) printf "%d", (t - a) * 100 / t; else print 0}' /proc/meminfo
}

run_checks() {
    local alerts=0
    local cpu mem procs

    cpu=$(cpu_usage)
    if (( cpu > CPU_THRESHOLD )); then
        alert "CPU usage is ${cpu}% (threshold ${CPU_THRESHOLD}%). Top processes:"
        ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 6 | tee -a "$LOG_FILE" || true
        alerts=$((alerts + 1))
    else
        info "CPU usage ${cpu}% (threshold ${CPU_THRESHOLD}%)"
    fi

    mem=$(mem_usage)
    if (( mem > MEM_THRESHOLD )); then
        alert "Memory usage is ${mem}% (threshold ${MEM_THRESHOLD}%). Top processes:"
        ps -eo pid,comm,%mem,rss --sort=-%mem | head -n 6 | tee -a "$LOG_FILE" || true
        alerts=$((alerts + 1))
    else
        info "Memory usage ${mem}% (threshold ${MEM_THRESHOLD}%)"
    fi

    # one line per real filesystem: "<mount point> <percent used>"
    local mount used
    while read -r mount used; do
        if (( used > DISK_THRESHOLD )); then
            alert "Disk ${mount} is ${used}% full (threshold ${DISK_THRESHOLD}%)"
            alerts=$((alerts + 1))
        else
            info "Disk ${mount} ${used}% full (threshold ${DISK_THRESHOLD}%)"
        fi
    done < <(df -P -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null \
                | awk 'NR > 1 && $5 ~ /%$/ {gsub("%", "", $5); print $6, $5}')

    procs=$(ps -e --no-headers | wc -l)
    if (( procs > PROC_THRESHOLD )); then
        alert "${procs} processes are running (threshold ${PROC_THRESHOLD})"
        alerts=$((alerts + 1))
    else
        info "Running processes ${procs} (threshold ${PROC_THRESHOLD})"
    fi

    if (( alerts > 0 )); then
        echo "$(timestamp) Health check finished with ${alerts} alert(s), see ${LOG_FILE}"
        return 1
    fi
    echo "$(timestamp) Health check finished, system healthy"
    return 0
}

if (( INTERVAL > 0 )); then
    echo "Checking every ${INTERVAL}s, alerts go to ${LOG_FILE}. Press Ctrl+C to stop."
    while true; do
        run_checks || true
        sleep "$INTERVAL"
    done
fi

run_checks
