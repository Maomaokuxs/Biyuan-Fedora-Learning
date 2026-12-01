#!/bin/bash
# cpu.sh — 对齐 waybar custom/cpu（含 system_hidden 折叠语义）
# 瞬时占用：/proc/stat 两次采样（间隔 0.5s）算差值。单次采样只能算出
# 开机以来的平均值，满载时也会显示 11% 左右，错得离谱还不报错。
if [ -f ~/.cache/by-mgr/waybar_system_hidden ]; then
  echo '{"text":"","class":"hidden"}'
else
  sample() { grep 'cpu ' /proc/stat | awk '{print ($2+$4), ($2+$4+$5)}'; }
  read -r busy1 total1 <<< "$(sample)"
  sleep 0.5
  read -r busy2 total2 <<< "$(sample)"
  den=$((total2 - total1))
  [ "$den" -le 0 ] && den=1
  usage=$(( (busy2 - busy1) * 100 / den ))
  printf '{"text":"'$'\uf4bc'' %s%%"}' "$usage"
fi
