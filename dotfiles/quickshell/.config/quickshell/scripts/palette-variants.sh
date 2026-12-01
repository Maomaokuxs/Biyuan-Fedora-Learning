#!/bin/bash
# palette-variants.sh <wallpaper>
# 打印一张壁纸的 4 套配色变体（wallust/hellwal × 深/浅），带磁盘缓存。
# 输出：4 行，每行 "engine|mode|{huehub palette --json 输出}"，与控制中心
# 壁纸页 palProc 原先的内联循环输出格式一致。
#
# 缓存：~/.cache/by-mgr/palette-variants/<sha1>.txt，键 = 壁纸路径 + mtime + 大小。
# 壁纸换了、原地改了都会重新生成；切回以前的壁纸直接命中旧缓存。
# 只有 4 行都含有效 JSON 才落盘；取色失败时不缓存，下次再试。
# 缓存文件很小（每份几 KB），过期清理直接删整个目录即可。
#
# 取色输入：是当前壁纸且缩略图新鲜时用缩略图（~/.cache/by-mgr/work-small.png），
# 和 theme-sync.sh 用的同一张图，颜色一致且快得多（原图 4 秒/次 → 缩略图 0.2 秒/次）；
# 否则用原图。缓存键始终按原壁纸算，缩略图是单文件反复覆盖、mtime 不稳定，
# 按它算键切回旧壁纸会命中不了。

set -u

WALL="${1:-}"
if [ -z "$WALL" ] || [ ! -f "$WALL" ]; then
    echo "palette-variants: wallpaper not found: $WALL" >&2
    exit 1
fi

HUEHUB="$HOME/.local/bin/huehub"
CACHE_DIR="$HOME/.cache/by-mgr/palette-variants"
mkdir -p "$CACHE_DIR"

# 缓存键按原壁纸算（稳定身份）。
read -r MTIME SIZE < <(stat -c '%Y %s' -- "$WALL" 2>/dev/null) || exit 1
KEY=$(printf '%s|%s|%s' "$WALL" "$MTIME" "$SIZE" | sha1sum | cut -d' ' -f1)
CACHE="$CACHE_DIR/$KEY.txt"

# 缓存命中：文件存在、非空、4 行都含 JSON。
if [ -s "$CACHE" ] && [ "$(grep -c '{' "$CACHE")" -ge 4 ]; then
    cat "$CACHE"
    exit 0
fi

# 取色输入：当前壁纸 + 缩略图新鲜（比壁纸文件新，即是本次换壁纸生成的）
# 就用缩略图，否则用原图。
SRC="$WALL"
LAST=$(cat ~/.cache/by-mgr/last-wallpaper 2>/dev/null)
SMALL="$HOME/.cache/by-mgr/work-small.png"
if [ -n "$LAST" ] && [ "$WALL" = "$LAST" ] && [ -f "$SMALL" ]; then
    SMALL_MTIME=$(stat -c '%Y' -- "$SMALL" 2>/dev/null || echo 0)
    if [ "$SMALL_MTIME" -ge "$MTIME" ]; then
        SRC="$SMALL"
    fi
fi

# 缓存未命中：生成 4 套变体。
TMP="$CACHE.tmp.$$"
: > "$TMP"
for spec in "wallust dark" "wallust light" "hellwal dark" "hellwal light"; do
    set -- $spec
    j=$("$HUEHUB" palette --json --"$2" --engine "$1" --wallpaper "$SRC" 2>/dev/null)
    printf '%s|%s|%s\n' "$1" "$2" "$j" >> "$TMP"
done

if [ "$(grep -c '{' "$TMP")" -ge 4 ]; then
    mv "$TMP" "$CACHE"
    cat "$CACHE"
else
    # 取色不全：不落盘，把拿到的部分照常输出（控制中心会跳过无效行）。
    cat "$TMP"
    rm -f "$TMP"
    exit 1
fi
