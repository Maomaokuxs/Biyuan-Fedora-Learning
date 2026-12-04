#!/bin/bash
# engine-switch.sh <wallust|hellwal> [wallpaper]
# 切取色器：写 ~/.config/by-mgr/theme-engine，并同步写
# ~/.config/huehub/config.toml 的 engine 项（保留 [saturation] 等其他内容）；
# 有壁纸就对它重跑 theme-sync.sh，让新取色器生效。
set -u

ENG="${1:-}"
WALL="${2:-}"

[ "$ENG" = wallust ] || [ "$ENG" = hellwal ] || { echo "engine-switch: unknown engine: $ENG" >&2; exit 1; }

printf '%s' "$ENG" > ~/.config/by-mgr/theme-engine

CFG=~/.config/huehub/config.toml
if [ -f "$CFG" ] && grep -q '^engine *=' "$CFG"; then
    sed -i "s/^engine *=.*/engine = \"$ENG\"/" "$CFG"
elif [ -f "$CFG" ]; then
    sed -i "1i engine = \"$ENG\"" "$CFG"
else
    mkdir -p ~/.config/huehub
    printf 'engine = "%s"\n' "$ENG" > "$CFG"
fi

if [ -n "$WALL" ] && [ -f "$WALL" ]; then
    bash ~/.config/niri/scripts/theme-sync.sh "$WALL"
fi
