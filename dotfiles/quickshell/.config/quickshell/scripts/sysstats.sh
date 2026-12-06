#!/bin/bash
# sysstats.sh — 输出系统状态 JSON：{"cpu":12,"mem":35,"memUsed":5.4,"memTotal":15.2,"temp":42}
# CPU 占用用 /proc/stat 两次采样差分（上次值存 ~/.cache/by-mgr/qs-cpu-prev，首次跑输出 0）。
# 内存用 /proc/meminfo；温度读 thermal_zone0（acpitz），读不到则为 0。
PREV_FILE="${HOME}/.cache/by-mgr/qs-cpu-prev"
mkdir -p "$(dirname "$PREV_FILE")"

read -r _ u n s i io irq sir st g gn < /proc/stat
total=$((u + n + s + i + io + irq + sir + st + g + gn))
idle=$((i + io))
cpu=0
if [ -f "$PREV_FILE" ]; then
    read -r pt pi < "$PREV_FILE"
    dt=$((total - pt)); di=$((idle - pi))
    if [ "$dt" -gt 0 ]; then
        cpu=$((100 * (dt - di) / dt))
    fi
fi
echo "$total $idle" > "$PREV_FILE"

mem_total_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
mem_avail_kb=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
mem_used_kb=$((mem_total_kb - mem_avail_kb))
mem_pct=0
if [ "$mem_total_kb" -gt 0 ]; then
    mem_pct=$((100 * mem_used_kb / mem_total_kb))
fi
mem_used_gb=$(awk -v k="$mem_used_kb" 'BEGIN {printf "%.1f", k/1024/1024}')
mem_total_gb=$(awk -v k="$mem_total_kb" 'BEGIN {printf "%.1f", k/1024/1024}')

temp=0
if [ -r /sys/class/thermal/thermal_zone0/temp ]; then
    temp_raw=$(cat /sys/class/thermal/thermal_zone0/temp)
    temp=$((temp_raw / 1000))
fi

printf '{"cpu":%d,"mem":%d,"memUsed":%s,"memTotal":%s,"temp":%d}\n' "$cpu" "$mem_pct" "$mem_used_gb" "$mem_total_gb" "$temp"
