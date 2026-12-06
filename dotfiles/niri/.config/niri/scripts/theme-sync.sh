#!/bin/bash
# theme-sync.sh — 统一配色分发引擎
#
# 依赖: sudo dnf install -y huehub jq libnotify awww

# 优先级隔离：最低 CPU/IO 优先级，避免取色抢占 awww 渲染（不锁核，交给调度器）
# 哨兵变量防止重执行后再次进入自身（否则无限 exec 循环）
if [ -z "$BY_MGR_NICED" ]; then
    export BY_MGR_NICED=1
    exec nice -n 19 ionice -c 3 bash "$0" "$@"
fi

# by-mgr 运行时路径（只此一处定义，改路径只改这里；.cache 的路径不在此列）
BY_MGR_DIR="$HOME/.config/by-mgr"
BY_MGR_CONFIG_DIR="$BY_MGR_DIR/config"
BY_MGR_STATE_DIR="$BY_MGR_DIR/state"
BY_MGR_DATA_DIR="$BY_MGR_DIR/data"
BY_MGR_TEMPLATES_DIR="$BY_MGR_DIR/templates"
# 由文件夹派生的输出文件
SELECTED_VARIANT_FILE="$BY_MGR_STATE_DIR/selected-variant"
DEFAULT_PALETTE_FILE="$BY_MGR_STATE_DIR/default-palette.json"
PALETTE_MODE_FILE="$BY_MGR_STATE_DIR/palette-mode"
STARSHIP_BASE_TPL="$BY_MGR_TEMPLATES_DIR/starship_base.toml"

# 用法: theme-sync.sh [--debug] [--no-render] [--preview] [wallpaper]
# --no-render: 调用方（如 waypaper）已自行渲染壁纸时，跳过 awww 切换动画，仅同步配色
# --preview: 干跑模式：只跑取色 + 昼夜后处理 + 对比度守卫，算出最终四色后以
#   JSON {"bg","fg","accent","muted"} 打印到 stdout 就退出；不写盘、不动 KDE/GTK/
#   kitty/fcitx、不发通知、不渲染壁纸、不改 last-wallpaper / waypaper 配置。
#   stdout 除这一行 JSON 外不输出任何内容（失败时静默 exit 1）。
DEBUG=false; NO_RENDER=false; PREVIEW=false; WALLPAPER_ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --debug)     DEBUG=true ;;
        --no-render) NO_RENDER=true ;;
        --preview)   PREVIEW=true ;;
        *)           WALLPAPER_ARG="$1" ;;
    esac
    shift
done
_debug() { $DEBUG && echo "[DEBUG] $(date +%H:%M:%S) $*" >> /tmp/theme-sync-debug.log; }

_debug "========== theme-sync START =========="
_debug "PID=$$ ARG=$WALLPAPER_ARG NO_RENDER=$NO_RENDER"


# ==========================================
# 0. 壁纸检测：传入路径 > 自动检测 > 缓存兜底
# ==========================================

# 0b. 通知管理器探测：看谁真正持有 org.freedesktop.Notifications。
# mako 与 quickshell 自带中心同时只能活一个（dunst 已退役，探测保留），
# 配色分发与重载必须找对正主。返回 mako|dunst|quickshell|none。
detect_notif_manager() {
    local cmd
    cmd=$(busctl --user status org.freedesktop.Notifications 2>/dev/null | grep -m1 '^CommandLine=' | cut -d= -f2-)
    case "$cmd" in
        *mako*) echo mako; return ;;
        *dunst*) echo dunst; return ;;
        *quickshell*) echo quickshell; return ;;
    esac
    if pgrep -x mako >/dev/null 2>&1; then echo mako;
    elif pgrep -x dunst >/dev/null 2>&1; then echo dunst;
    else echo none; fi
}

# 0c. 当前启用的栏：quickshell 还是 waybar（只看进程名）。
# 配色分发只管写文件；要不要发重载信号看它，避免给没跑的栏放空枪。
detect_bar() {
    if pgrep -f "quickshell.*Documents/quickshell" >/dev/null 2>&1; then echo quickshell;
    elif pgrep -x quickshell >/dev/null 2>&1; then echo quickshell;
    elif pgrep -x waybar >/dev/null 2>&1; then echo waybar;
    else echo none; fi
}
detect_wallpaper() {
    # KDE Plasma 环境下优先读 Plasma 配置
    if pgrep -x plasmashell >/dev/null 2>&1; then
        if [ -f "$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc" ]; then
            local wp
            wp=$(grep -Po '^Image=\K.*' "$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc" | head -1)
            if [ -n "$wp" ]; then
                wp="${wp#file://}"
                wp="${wp#file:}"
                [ -n "$wp" ] && [ -f "$wp" ] && echo "$wp" && return 0
fi
        fi
    fi

    # 方法1: waypaper 配置
    if [ -f "$HOME/.config/waypaper/config.ini" ]; then
        local wp
        wp=$(grep -Po '^wallpaper\s*=\s*\K.*' "$HOME/.config/waypaper/config.ini" | head -1)
        wp="${wp/#\~/$HOME}"   # 仅展开 ~，不用 eval（防止文件名含 & 等元字符被截断）
        [ -n "$wp" ] && [ -f "$wp" ] && echo "$wp" && return 0
    fi

    # 方法2: KDE Plasma 配置（兼容 file:// 前缀，非 KDE 环境兜底）
    if [ -f "$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc" ]; then
        local wp
        wp=$(grep -Po '^Image=\K.*' "$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc" | head -1)
        if [ -n "$wp" ]; then
            wp="${wp#file://}"
            wp="${wp#file:}"
            [ -n "$wp" ] && [ -f "$wp" ] && echo "$wp" && return 0
        fi
    fi

    # 方法3: 缓存兜底
    if [ -f "$HOME/.cache/by-mgr/last-wallpaper" ]; then
        local wp
        wp=$(cat "$HOME/.cache/by-mgr/last-wallpaper")
        [ -n "$wp" ] && [ -f "$wp" ] && echo "$wp" && return 0
    fi

    return 1
}

WALLPAPER=""
if [ -n "$WALLPAPER_ARG" ] && [ -f "$WALLPAPER_ARG" ]; then
    WALLPAPER=$(readlink -f "$WALLPAPER_ARG")
    _debug "wallpaper arg provided: $WALLPAPER_ARG"
else
    if ! $PREVIEW; then echo ">> 未提供壁纸路径，尝试自动检测..."; fi
    WALLPAPER=$(detect_wallpaper)
fi

# 当前接管通知总线的管理器（mako|dunst|quickshell|none），配色分发与重载找正主
NOTIF_MGR=$(detect_notif_manager)
_debug "notification manager: $NOTIF_MGR"
# 当前启用的栏（quickshell|waybar|none），重载信号只发给在跑的那个
BAR=$(detect_bar)
_debug "active bar: $BAR"

# 通知收敛：全脚本只允许一个 notify-send 出口。每次换壁纸最多弹一个
# mako 通知：失败时立即弹一次、调用方随即退出；成功时只弹一次。
_NOTIFIED=0
notify_once() {  # $1: 标题 $2: 正文 $3: 图标（默认 dialog-error） $4: 毫秒（默认 5000）
    [ "$_NOTIFIED" = 1 ] && return 0
    _NOTIFIED=1
    notify-send -i "${3:-dialog-error}" "$1" "$2" -t "${4:-5000}" 2>/dev/null &
}

if [ -z "$WALLPAPER" ] || [ ! -f "$WALLPAPER" ]; then
    _debug "wallpaper detected: $WALLPAPER"
    if ! $PREVIEW; then
        echo -e "\033[0;31m错误: 无法获取壁纸路径。\033[0m"
        notify_once "主题同步失败（壁纸路径）" "无法获取壁纸路径"
    fi
    exit 1
fi

# 高分辨率优化：只解一次原图生成工作小图（最长边 1024），后续 huehub palette/KDE 全用它
# 同一壁纸直接复用缓存，避免每次 ffmpeg 重解 9K 原图
mkdir -p "$HOME/.cache/by-mgr"
WORK_CACHE="$HOME/.cache/by-mgr/work-small.png"
WORK_CACHE_ID="$HOME/.cache/by-mgr/work-small.id"
WORK_ID=$(stat -c '%d-%i-%s-%Y' "$WALLPAPER" 2>/dev/null)
if [ -f "$WORK_CACHE" ] && [ "$(cat "$WORK_CACHE_ID" 2>/dev/null)" = "$WORK_ID" ]; then
    WORK_SMALL="$WORK_CACHE"
    _debug "work image cache hit"
else
    WORK_SMALL=$(mktemp /tmp/by-mgr-work-XXXXXX.png)
    trap 'rm -f "$WORK_SMALL"' EXIT
    if command -v ffmpeg &>/dev/null; then
        timeout 15 ffmpeg -y -loglevel error -i "$WALLPAPER" -vf "scale=1024:-1" "$WORK_SMALL" 2>/dev/null
    fi
    if [ ! -s "$WORK_SMALL" ]; then
        python3 - "$WALLPAPER" "$WORK_SMALL" <<'PY' 2>/dev/null
import sys
try:
    from PIL import Image
    img = Image.open(sys.argv[1]).convert('RGB')
    img.thumbnail((1024, 1024))
    img.save(sys.argv[2])
except Exception:
    pass
PY
    fi
    if [ -s "$WORK_SMALL" ]; then
        cp -f "$WORK_SMALL" "$WORK_CACHE" 2>/dev/null
        echo "$WORK_ID" > "$WORK_CACHE_ID" 2>/dev/null
    else
        WORK_SMALL="$WALLPAPER"
    fi
    _debug "work image: $WORK_SMALL"
fi

# 缓存壁纸路径，检测是否真正变更
mkdir -p "$HOME/.cache/by-mgr"
last_wp=$(cat "$HOME/.cache/by-mgr/last-wallpaper" 2>/dev/null)
if [ "$WALLPAPER" == "$last_wp" ]; then
    WALLPAPER_CHANGED=false
else
    WALLPAPER_CHANGED=true
    # --preview 不写 last-wallpaper：预览只是算算色，不能让系统以为壁纸换了
    if ! $PREVIEW; then
        echo "$WALLPAPER" > "$HOME/.cache/by-mgr/last-wallpaper.tmp.$$"
        mv -f "$HOME/.cache/by-mgr/last-wallpaper.tmp.$$" "$HOME/.cache/by-mgr/last-wallpaper"
        # 换壁纸时取消选定：selected-palette.json 是钉死某张壁纸的色值，
        # 壁纸换了就清掉，取色回到壁纸；取色方式（selected-variant 的引擎）
        # 不清，下面的取色仍用那个引擎。
        rm -f "$HOME/.cache/by-mgr/selected-palette.json"
    fi
    # 回写 waypaper 配置：换壁纸入口有多条（随机脚本/rofi/waypaper UI），
    # 但昼夜切换走自动检测时优先读 waypaper config.ini；此处统一回写，
    # 否则检测到过期路径会把壁纸拽回旧图（A→B 后切昼夜跳回 A 的根因）。
    # --preview 不碰此文件。
    WAYPAPER_INI="$HOME/.config/waypaper/config.ini"
    if ! $PREVIEW && [ -f "$WAYPAPER_INI" ]; then
        WP_SHORT="${WALLPAPER/#$HOME/\~}"
        WP_ESC=$(printf '%s' "$WP_SHORT" | sed 's/[&|\\]/\\&/g')
        if grep -q '^[[:space:]]*wallpaper[[:space:]]*=' "$WAYPAPER_INI"; then
            sed -i "s|^[[:space:]]*wallpaper[[:space:]]*=.*|wallpaper = $WP_ESC|" "$WAYPAPER_INI"
        elif grep -q '^\[Settings\]' "$WAYPAPER_INI"; then
            sed -i "/^\[Settings\]/a wallpaper = $WP_ESC" "$WAYPAPER_INI"
        fi
        _debug "waypaper config synced to $WP_SHORT"
    fi
fi

# 检测是否在 KDE Plasma 环境下（避免与 KDE 壁纸管理冲突）
IN_KDE=false
_debug "IN_KDE=$IN_KDE WAYLAND=$WAYLAND_DISPLAY"
if pgrep -x plasmashell >/dev/null 2>&1; then
    IN_KDE=true
fi

# Wayland 壁纸渲染：仅在非 KDE 环境且调用方未自行渲染时执行
# 壁纸未变化时跳过重渲染（9K 图一次 2.7 秒），只做配色同步；
# 但跨会话 daemon 不保留状态：当前没在显示这张图就必须重渲染，否则新登录黑屏
# --preview 不渲染（只算色），也不打印任何内容
if $PREVIEW; then
    _debug "preview mode: skip awww render"
elif [ -n "$WAYLAND_DISPLAY" ] && ! $IN_KDE && ! $NO_RENDER; then
    if command -v awww &> /dev/null; then
        # awww 0.12+ 没有 init 子命令：daemon 不在就起一个（起完等 1 秒再发图）
        if ! awww query &>/dev/null; then
            (awww-daemon >/dev/null 2>&1 & disown)
            sleep 1
        fi
        # Overview backdrop 专用实例（namespace=backdrop），缺了就兜底拉起，与主实例一起被 img -a 喂图
        if ! awww query --namespace backdrop &>/dev/null; then
            (awww-daemon --namespace backdrop >/dev/null 2>&1 & disown)
            sleep 1
        fi
        if [ "$WALLPAPER_CHANGED" = true ]; then
            awww img -a "$WALLPAPER" --transition-type random --transition-pos center --transition-duration 2
        elif ! awww query 2>/dev/null | grep -Fq "image: $WALLPAPER"; then
            _debug "daemon lost image across sessions, re-render"
            awww img -a "$WALLPAPER" --transition-type random --transition-pos center --transition-duration 2
        else
            _debug "wallpaper unchanged, skip awww re-render"
        fi
    fi
elif $NO_RENDER; then
    echo ">> 调用方已渲染壁纸，跳过切换动画（仅同步配色）"
    _debug "render skipped by --no-render"
elif ! $IN_KDE; then
    echo -e "\033[0;33m检测到当前非 Wayland 图形环境，已跳过壁纸实时渲染。\033[0m"
fi

# ==========================================
# 1. 取色：huehub palette --json（只取色，不分发）
# ==========================================
# huehub 是颜色中转站：本脚本调 `huehub palette --json` 拿调色板 JSON
#（16 色 + special.background/foreground/cursor，wallust/hellwal 引擎
# 回落由 huehub 内部处理）；昼夜推导直接调 `huehub palette --theme-json`
# 拿结果（推导只在 huehub src/theme.rs 里一份，不再用 python 复算），
# 分发仍由本脚本做，不再调 `huehub apply`。
# 选色契约（与 huehub apply 的 resolve_selection 一致）：
#   palette-mode=default 且 default-palette.json 存在 → 两昼夜都用该静态调色板；
#   否则 selected-palette.json 存在且非空 → 仅当前昼夜用它，另一昼夜仍从壁纸取；
#   否则两昼夜都从壁纸取。静态 default 时昼夜均值取调色板 background，
#   其余情况取壁纸均值（与 huehub apply 的 average_for 一致）。
if ! $PREVIEW; then echo ">> 正在分析壁纸色彩 (huehub palette)..."; fi

# 昼夜：读 gsettings 判
THEME_NIGHT=false
[ "$(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null)" = "'prefer-dark'" ] && THEME_NIGHT=true
_debug "theme mode night=$THEME_NIGHT"
if $THEME_NIGHT; then MODE_FLAG="--dark"; OTHER_MODE_FLAG="--light"; else MODE_FLAG="--light"; OTHER_MODE_FLAG="--dark"; fi

# engine=off 短路：不取色、不分发（壁纸编排已在前面完成）。--preview
# 时按失败处理（不输出 JSON，静默 exit 1），与旧预览失败行为一致。
ENGINE_SETTING="${THEME_ENGINE:-$(awk -F= '/^engine *=/ {gsub(/[" ]/, "", $2); print $2; exit}' "$HOME/.config/huehub/config.toml" 2>/dev/null)}"
ENGINE_SETTING="$(printf '%s' "$ENGINE_SETTING" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
if [ "$ENGINE_SETTING" = "off" ]; then
    _debug "engine=off, skip color sync"
    if $PREVIEW; then exit 1; else exit 0; fi
fi

# 选中的取色方式（控制中心点色卡时记在 selected-variant）：换壁纸只清色值、
# 不清方式，取色仍用这个引擎；无选中时走 THEME_ENGINE/默认。
if [ -f "$SELECTED_VARIANT_FILE" ]; then
    _VARIANT_ENGINE=$(cut -d'|' -f1 "$SELECTED_VARIANT_FILE" 2>/dev/null | tr -d '[:space:]')
    case "$_VARIANT_ENGINE" in
        wallust|hellwal) export THEME_ENGINE="$_VARIANT_ENGINE" ;;
    esac
fi

DEFAULT_PALETTE="$DEFAULT_PALETTE_FILE"
SELECTED_PALETTE="$HOME/.cache/by-mgr/selected-palette.json"
PALETTE_MODE="$(cat "$PALETTE_MODE_FILE" 2>/dev/null | tr -d '[:space:]')"
PALETTE_SRC="wallpaper"
if [ "$PALETTE_MODE" = "default" ] && [ -f "$DEFAULT_PALETTE" ]; then
    PALETTE_SRC="default"
elif [ -s "$SELECTED_PALETTE" ]; then
    PALETTE_SRC="selected"
fi
_debug "palette source: $PALETTE_SRC (mode=$PALETTE_MODE)"

# 取一昼夜的调色板 JSON（$1: --light|--dark）。失败时 stderr 进 $HUEHUB_ERR 供报错用。
HUEHUB_ERR=$(mktemp /tmp/by-mgr-huehub-err-XXXXXX)
huehub_palette_json() {
    local flag="$1"
    if [ "$PALETTE_SRC" = "default" ]; then
        huehub palette --json "$flag" --palette "$DEFAULT_PALETTE" 2>"$HUEHUB_ERR"
    elif [ "$PALETTE_SRC" = "selected" ] && [ "$flag" = "$MODE_FLAG" ]; then
        huehub palette --json "$flag" --palette "$SELECTED_PALETTE" 2>"$HUEHUB_ERR"
    else
        huehub palette --json "$flag" --wallpaper "$WORK_SMALL" 2>"$HUEHUB_ERR"
    fi
}
huehub_fail() {  # $1: 哪一步，如 palette(--dark) / theme-json(--dark)
    local reason comp
    reason=$(head -1 "$HUEHUB_ERR" 2>/dev/null | sed 's/^huehub: //')
    [ -n "$reason" ] || reason="huehub palette 取色失败"
    case "$1" in
        palette*) comp="huehub palette" ;;
        theme-json*) comp="theme-json" ;;
        *) comp="$1" ;;
    esac
    _debug "huehub failed ($1): $reason"
    if ! $PREVIEW; then
        echo -e "\033[0;31m$reason，已保留原配色。\033[0m"
        notify_once "主题同步失败（$comp）" "$reason"
    fi
    rm -f "$HUEHUB_ERR"
    exit 1
}

JSON_DATA=$(huehub_palette_json "$MODE_FLAG")
if [ $? -ne 0 ] || [ -z "$JSON_DATA" ]; then huehub_fail "palette($MODE_FLAG)"; fi
_debug "huehub palette returned $(echo "$JSON_DATA" | wc -c) bytes"

# 另一昼夜的调色板（只为 KDE 的另一套 .colors；失败只告警，不致命，
# 沿用磁盘上另一套旧文件）。--preview 不取。
OTHER_JSON_DATA=""
if ! $PREVIEW; then
    OTHER_JSON_DATA=$(huehub_palette_json "$OTHER_MODE_FLAG")
    if [ $? -ne 0 ] || [ -z "$OTHER_JSON_DATA" ]; then
        echo -e "\033[0;33m另一昼夜取色失败，仅生成当前昼夜的 .colors（KDE 另一套沿用旧文件）\033[0m"
        _debug "other mode palette failed, KDE other file skipped"
        OTHER_JSON_DATA=""
    fi
fi

# 壁纸均值（huehub 的 average_color）：PIL 32x32 均值，与 huehub 算出的一致
#（实测同缩略图均为 #cfb4b7）。静态 default 时取调色板 background。
if [ "$PALETTE_SRC" = "default" ]; then
    AVGHEX=$(echo "$JSON_DATA" | jq -r '.special.background // "#808080"' | tr -d '#')
else
    AVGHEX=$(python3 - "$WORK_SMALL" <<'PY' 2>/dev/null
import sys
try:
    from PIL import Image
    img = Image.open(sys.argv[1]).convert('RGB').resize((32, 32))
    px = list(img.getdata())
    n = len(px)
    r = sum(p[0] for p in px) // n; g = sum(p[1] for p in px) // n; b = sum(p[2] for p in px) // n
    print(f'{r:02x}{g:02x}{b:02x}')
except Exception:
    print('808080')
PY
)
fi

# 昼夜推导：直接调 huehub palette --theme-json 拿推导结果（推导只在
# huehub 里一份，见 src/theme.rs derive_day/derive_night）。与
# huehub_palette_json 同源，但额外传 --wallpaper 让 huehub 用壁纸均值
# 做昼夜推导（default 时不传，沿用调色板 background）。
# 另一昼夜失败只告警、不致命（KDE 另一套沿用旧文件）；--preview 只取当前昼夜。
huehub_theme_json() {
    local flag="$1"
    if [ "$PALETTE_SRC" = "default" ]; then
        huehub palette --theme-json "$flag" --palette "$DEFAULT_PALETTE" 2>"$HUEHUB_ERR"
    elif [ "$PALETTE_SRC" = "selected" ] && [ "$flag" = "$MODE_FLAG" ]; then
        huehub palette --theme-json "$flag" --palette "$SELECTED_PALETTE" --wallpaper "$WORK_SMALL" 2>"$HUEHUB_ERR"
    else
        # 动态取色：先整图取 16 色同步（huehub_palette_json），再从四区
        # 各出 16 色、按原算法挑 bg/fg/accent/muted（--quadrant-theme）。
        huehub palette --theme-json "$flag" --wallpaper "$WORK_SMALL" --quadrant-theme 2>"$HUEHUB_ERR"
    fi
}
parse_theme_json() {  # $1: theme-json 输出；$2: 前缀 DAY|NIGHT
    local j="$1" p="$2"
    printf -v "${p}_BG" '%s' "$(echo "$j" | jq -r '.bg // empty')"
    printf -v "${p}_FG" '%s' "$(echo "$j" | jq -r '.fg // empty')"
    printf -v "${p}_ACCENT" '%s' "$(echo "$j" | jq -r '.accent // empty')"
    printf -v "${p}_MUTED" '%s' "$(echo "$j" | jq -r '.muted // empty')"
}
DAY_BG=""; DAY_FG=""; DAY_ACCENT=""; DAY_MUTED=""
NIGHT_BG=""; NIGHT_FG=""; NIGHT_ACCENT=""; NIGHT_MUTED=""
CUR_TJ=$(huehub_theme_json "$MODE_FLAG")
if [ $? -ne 0 ] || [ -z "$CUR_TJ" ]; then huehub_fail "theme-json($MODE_FLAG)"; fi
OTHER_TJ=""
if ! $PREVIEW; then
    OTHER_TJ=$(huehub_theme_json "$OTHER_MODE_FLAG")
    if [ $? -ne 0 ] || [ -z "$OTHER_TJ" ]; then
        echo -e "\033[0;33m另一昼夜推导失败，仅生成当前昼夜的 .colors（KDE 另一套沿用旧文件）\033[0m"
        _debug "other mode theme-json failed, KDE other file skipped"
        OTHER_TJ=""
    fi
fi
if [ "$MODE_FLAG" = "--light" ]; then
    parse_theme_json "$CUR_TJ" DAY
    [ -n "$OTHER_TJ" ] && parse_theme_json "$OTHER_TJ" NIGHT
else
    parse_theme_json "$CUR_TJ" NIGHT
    [ -n "$OTHER_TJ" ] && parse_theme_json "$OTHER_TJ" DAY
fi
if $THEME_NIGHT; then
    BG=$NIGHT_BG; FG=$NIGHT_FG; ACCENT=$NIGHT_ACCENT; MUTED=$NIGHT_MUTED
else
    BG=$DAY_BG; FG=$DAY_FG; ACCENT=$DAY_ACCENT; MUTED=$DAY_MUTED
fi

if [[ ! "$BG" =~ ^# ]] || [[ ! "$ACCENT" =~ ^# ]]; then
    if ! $PREVIEW; then echo -e "\033[0;31m提取颜色失败。\033[0m"; fi
    rm -f "$HUEHUB_ERR"
    exit 1
fi

if ! $THEME_NIGHT; then
    # Kitty 专用底：只兑 35% 白，保留 65% 壁纸主色，半透明下仍看得出主色调
    KITTY_BG=$(python3 - "$AVGHEX" <<'PY'
import sys
h = sys.argv[1]
r, g, b = (int(h[i:i+2], 16) for i in (0, 2, 4))
print('#%02x%02x%02x' % tuple(round(c*0.65 + 255*0.35) for c in (r, g, b)))
PY
)
    _debug "kitty day bg=$KITTY_BG"
fi

# --preview 干跑出口：最终四色已算出（与实际应用同一段取色 + 昼夜推导），
# 只打印这一行 JSON 到 stdout 就退出；之后 KDE/GTK/kitty/fcitx
# 分发与 global-palette.env 落盘一概不跑。
if $PREVIEW; then
    printf '{"bg":"%s","fg":"%s","accent":"%s","muted":"%s"}\n' "$BG" "$FG" "$ACCENT" "$MUTED"
    rm -f "$HUEHUB_ERR"
    exit 0
fi

echo -e "\033[0;32m调色板生成成功！\033[0m"
_debug "colors: BG=$BG FG=$FG ACCENT=$ACCENT MUTED=$MUTED"
echo "   背景: $BG | 文字: $FG | 强调色: $ACCENT | 辅色: $MUTED"
rm -f "$HUEHUB_ERR"


# ==========================================
# 2. 核心：生成全系统唯一的中央色彩数据库
# ==========================================
# 串行化：曾出现多进程并发导致 palette棕/waybar灰/starship棕交错写；
# 锁只罩住落盘区（2段→J段），慢任务在锁外，不互相掐
mkdir -p "$HOME/.cache/by-mgr"
exec 9>"$HOME/.cache/by-mgr/theme-sync.lock"
# 防 fd 泄漏说明：FD_CLOEXEC 是各进程自有属性，子进程设了也管不到 bash 手里的 fd，
# 故不在此处设；真正的唯一长驻 spawn 点（J 段 fcitx5 重启）在调用处用 9>&- 断继承。
# 世代号：快速连点（壁纸卡连击）时只让最后一次落地。
# 慢任务（ffmpeg/huehub palette）在锁外并发、耗时不一，若直接串行写盘，
# 先点的可能后写完覆盖——表现为“点了蓝色最后停在粉色”。
# 每次启动先登记世代，进锁后验旧：过期直接静默退出。
RUN_ID="$$-$(date +%s%N)"
echo "$RUN_ID" > "$HOME/.cache/by-mgr/theme-sync.latest"
# 后到为准：锁被占说明有旧实例还在慢任务里转，干掉它们再进，
# 否则旧实例慢悠悠写完会覆盖本次结果、还多发一遍通知。
# 注意不能 pkill -f 裸匹配——自己命令行里也是裸 theme-sync.sh，会自杀；
# 白名单只放过自己($$)和直接父进程($PPID)。
if ! flock -n 9; then
    for _pid in $(pgrep -f "theme-sync\.sh" 2>/dev/null); do
        if [ "$_pid" != "$$" ] && [ "$_pid" != "$PPID" ]; then
            kill "$_pid" 2>/dev/null
        fi
    done
    # 最多等 120s：正常只剩可杀的 theme-sync 持有者，超时说明有外部进程占锁，
    # 大声失败而不是静默排队（之前静默排队攒了 20+ 进程还没人知道）。
    flock -w 120 9 || { echo "等待串行锁超时，放弃本次同步"; notify_once "主题同步失败（串行锁）" "串行锁被外部占用"; exit 1; }
fi
if [ "$(cat "$HOME/.cache/by-mgr/theme-sync.latest" 2>/dev/null)" != "$RUN_ID" ]; then
    echo "已有更新的同步请求，本次结果丢弃"
    exit 0
fi
echo "正在固化中央色彩数据库 -> global-palette.env"
TARGET_DIR="$HOME/.cache/by-mgr/hellwal"
mkdir -p "$TARGET_DIR"
PALETTE_FILE="$TARGET_DIR/global-palette.env"

# ---- 原子发布（整批）：核心配色文件先写同目录临时文件，全部生成完再一串 mv 上位 ----
# 读到的人只见整套旧版或整套新版；生成段被 kill 时现役文件毫发无损。
# 残留 tmp 由 stage_cleanup_stale 在每轮锁内清掉（只删 >10 分钟的，不误伤活进程）。
STAGE_LIST=()
stage_of() { echo "$1.tmp.$$"; }
stage_cleanup_stale() { find "$TARGET_DIR" -maxdepth 1 -name '*.tmp.*' -mmin +10 -delete 2>/dev/null; }
commit_staged() {
    trap '' TERM INT
    local f t
    for f in "${STAGE_LIST[@]}"; do
        t=$(stage_of "$f")
        [ -f "$t" ] || continue
        [ -e "$f" ] && chmod --reference="$f" "$t" 2>/dev/null
        mv -f "$t" "$f"
    done
    STAGE_LIST=()
    trap - TERM INT
}
stage_cleanup_stale

STAGE_LIST+=("$PALETTE_FILE")
echo "$JSON_DATA" | jq -r --arg bg "$BG" --arg fg "$FG" --arg acc "$ACCENT" --arg mut "$MUTED" '
  "BG=\"\($bg)\"",
  "FG=\"\($fg)\"",
  "ACCENT=\"\($acc)\"",
  "MUTED=\"\($mut)\"",
  (.colors | to_entries[] | "\(.key | ascii_upcase)=\"\(.value)\"")
' > "$(stage_of "$PALETTE_FILE")"

# 中央库附带 RGB 三元组形态（hex 供终端/配置文件，RGB 供 rgba()/rgb()/脚本计算）
python3 - "$(stage_of "$PALETTE_FILE")" <<'PYEOF'
import sys
p = sys.argv[1]
out = []
for ln in open(p).read().splitlines():
    out.append(ln)
    if '=' in ln:
        k, v = ln.split('=', 1)
        v = v.strip().strip('"')
        if v.startswith('#') and len(v) == 7:
            try:
                r, g, b = (int(v[i:i+2], 16) for i in (1, 3, 5))
                out.append(f'{k}_RGB="{r},{g},{b}"')
            except ValueError:
                pass
open(p, 'w').write('\n'.join(out) + '\n')
PYEOF

commit_staged
echo "   中央色彩数据库 -> $PALETTE_FILE"

# ==========================================
# 3. 分发：将唯一数据源映射到各应用配置文件
# ==========================================
echo "正在为各应用分发色彩配置..."
source "$PALETTE_FILE"

# --- GTK (hud-breeze)：colors.css 由中央调色板按 breeze 模板推导 ---
# 逻辑与 huehub src/gtk.rs distribute_gtk 一致：84 个变量、同名同序，
# 写 gtk-3.0 与 gtk-4.0 两份 colors.css；settings.ini 保 gtk-theme-name=hud-breeze。
GTK_OUT=$(python3 - "$BG" "$FG" "$ACCENT" "$THEME_NIGHT" <<'PYEOF' 2>&1
import os
import sys

VAR_ORDER = [
    "borders_breeze", "content_view_bg_breeze", "error_color_backdrop_breeze",
    "error_color_breeze", "error_color_insensitive_backdrop_breeze",
    "error_color_insensitive_breeze", "insensitive_base_color_breeze",
    "insensitive_base_fg_color_breeze", "insensitive_bg_color_breeze",
    "insensitive_borders_breeze", "insensitive_fg_color_breeze",
    "insensitive_selected_bg_color_breeze", "insensitive_selected_fg_color_breeze",
    "insensitive_unfocused_bg_color_breeze", "insensitive_unfocused_fg_color_breeze",
    "insensitive_unfocused_selected_bg_color_breeze",
    "insensitive_unfocused_selected_fg_color_breeze", "link_color_breeze",
    "link_visited_color_breeze", "success_color_backdrop_breeze",
    "success_color_breeze", "success_color_insensitive_backdrop_breeze",
    "success_color_insensitive_breeze", "theme_base_color_breeze",
    "theme_bg_color_breeze", "theme_button_background_backdrop_breeze",
    "theme_button_background_backdrop_insensitive_breeze",
    "theme_button_background_insensitive_breeze",
    "theme_button_background_normal_breeze",
    "theme_button_decoration_focus_backdrop_breeze",
    "theme_button_decoration_focus_backdrop_insensitive_breeze",
    "theme_button_decoration_focus_breeze",
    "theme_button_decoration_focus_insensitive_breeze",
    "theme_button_decoration_hover_backdrop_breeze",
    "theme_button_decoration_hover_backdrop_insensitive_breeze",
    "theme_button_decoration_hover_breeze",
    "theme_button_decoration_hover_insensitive_breeze",
    "theme_button_foreground_active_backdrop_breeze",
    "theme_button_foreground_active_backdrop_insensitive_breeze",
    "theme_button_foreground_active_breeze",
    "theme_button_foreground_active_insensitive_breeze",
    "theme_button_foreground_backdrop_breeze",
    "theme_button_foreground_backdrop_insensitive_breeze",
    "theme_button_foreground_insensitive_breeze",
    "theme_button_foreground_normal_breeze", "theme_fg_color_breeze",
    "theme_header_background_backdrop_breeze", "theme_header_background_breeze",
    "theme_header_background_light_breeze", "theme_header_foreground_backdrop_breeze",
    "theme_header_foreground_breeze",
    "theme_header_foreground_insensitive_backdrop_breeze",
    "theme_header_foreground_insensitive_breeze",
    "theme_hovering_selected_bg_color_breeze", "theme_selected_bg_color_breeze",
    "theme_selected_fg_color_breeze", "theme_text_color_breeze",
    "theme_titlebar_background_backdrop_breeze", "theme_titlebar_background_breeze",
    "theme_titlebar_background_light_breeze",
    "theme_titlebar_foreground_backdrop_breeze", "theme_titlebar_foreground_breeze",
    "theme_titlebar_foreground_insensitive_backdrop_breeze",
    "theme_titlebar_foreground_insensitive_breeze",
    "theme_unfocused_base_color_breeze", "theme_unfocused_bg_color_breeze",
    "theme_unfocused_fg_color_breeze",
    "theme_unfocused_selected_bg_color_alt_breeze",
    "theme_unfocused_selected_bg_color_breeze",
    "theme_unfocused_selected_fg_color_breeze", "theme_unfocused_text_color_breeze",
    "theme_unfocused_view_bg_color_breeze", "theme_unfocused_view_text_color_breeze",
    "theme_view_active_decoration_color_breeze",
    "theme_view_hover_decoration_color_breeze", "tooltip_background_breeze",
    "tooltip_border_breeze", "tooltip_text_breeze", "unfocused_borders_breeze",
    "unfocused_insensitive_borders_breeze", "warning_color_backdrop_breeze",
    "warning_color_breeze", "warning_color_insensitive_backdrop_breeze",
    "warning_color_insensitive_breeze",
]


def parse_hex(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def to_hex(c):
    return '#%02x%02x%02x' % c


def mix(a, b, t):
    return tuple(max(0, min(255, int(round(x + (y - x) * t)))) for x, y in zip(a, b))


def lum(c):
    def lin(v):
        v = v / 255
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (lin(v) for v in c)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


def build_vars(bg, fg, accent, dark):
    black, white = (0, 0, 0), (255, 255, 255)
    base = mix(bg, black, 0.30) if dark else mix(bg, white, 0.55)
    sel_fg = fg if contrast(accent, fg) >= contrast(accent, bg) else bg
    ins_fg = mix(bg, fg, 0.40)
    ins_base_fg = mix(bg, fg, 0.52)
    borders = mix(bg, fg, 0.22)
    btn_bg = mix(bg, fg, 0.07)
    if dark:
        error, warning, success = (255, 110, 129), (255, 115, 74), (100, 176, 70)
        link, link_v = (111, 159, 231), (217, 125, 207)
    else:
        error, warning, success = (224, 27, 36), (230, 97, 0), (46, 194, 126)
        link, link_v = (28, 113, 216), (145, 65, 172)
    v = {}
    v['borders_breeze'] = borders
    v['content_view_bg_breeze'] = base
    v['error_color_backdrop_breeze'] = error
    v['error_color_breeze'] = error
    v['error_color_insensitive_backdrop_breeze'] = mix(bg, error, 0.50)
    v['error_color_insensitive_breeze'] = mix(bg, error, 0.50)
    v['insensitive_base_color_breeze'] = base
    v['insensitive_base_fg_color_breeze'] = ins_base_fg
    v['insensitive_bg_color_breeze'] = bg
    v['insensitive_borders_breeze'] = mix(bg, fg, 0.13)
    v['insensitive_fg_color_breeze'] = ins_fg
    v['insensitive_selected_bg_color_breeze'] = mix(bg, accent, 0.30)
    v['insensitive_selected_fg_color_breeze'] = ins_fg
    v['insensitive_unfocused_bg_color_breeze'] = bg
    v['insensitive_unfocused_fg_color_breeze'] = ins_fg
    v['insensitive_unfocused_selected_bg_color_breeze'] = mix(bg, accent, 0.30)
    v['insensitive_unfocused_selected_fg_color_breeze'] = ins_fg
    v['link_color_breeze'] = link
    v['link_visited_color_breeze'] = link_v
    v['success_color_backdrop_breeze'] = success
    v['success_color_breeze'] = success
    v['success_color_insensitive_backdrop_breeze'] = mix(bg, success, 0.50)
    v['success_color_insensitive_breeze'] = mix(bg, success, 0.50)
    v['theme_base_color_breeze'] = base
    v['theme_bg_color_breeze'] = bg
    v['theme_button_background_backdrop_breeze'] = bg
    v['theme_button_background_backdrop_insensitive_breeze'] = bg
    v['theme_button_background_insensitive_breeze'] = bg
    v['theme_button_background_normal_breeze'] = btn_bg
    v['theme_button_decoration_focus_backdrop_breeze'] = accent
    v['theme_button_decoration_focus_backdrop_insensitive_breeze'] = mix(bg, accent, 0.50)
    v['theme_button_decoration_focus_breeze'] = accent
    v['theme_button_decoration_focus_insensitive_breeze'] = mix(bg, accent, 0.50)
    v['theme_button_decoration_hover_backdrop_breeze'] = accent
    v['theme_button_decoration_hover_backdrop_insensitive_breeze'] = mix(bg, accent, 0.50)
    v['theme_button_decoration_hover_breeze'] = accent
    v['theme_button_decoration_hover_insensitive_breeze'] = mix(bg, accent, 0.50)
    v['theme_button_foreground_active_backdrop_breeze'] = fg
    v['theme_button_foreground_active_backdrop_insensitive_breeze'] = ins_fg
    v['theme_button_foreground_active_breeze'] = sel_fg
    v['theme_button_foreground_active_insensitive_breeze'] = ins_fg
    v['theme_button_foreground_backdrop_breeze'] = fg
    v['theme_button_foreground_backdrop_insensitive_breeze'] = ins_fg
    v['theme_button_foreground_insensitive_breeze'] = ins_fg
    v['theme_button_foreground_normal_breeze'] = fg
    v['theme_fg_color_breeze'] = fg
    v['theme_header_background_backdrop_breeze'] = bg
    v['theme_header_background_breeze'] = bg
    v['theme_header_background_light_breeze'] = bg
    v['theme_header_foreground_backdrop_breeze'] = fg
    v['theme_header_foreground_breeze'] = fg
    v['theme_header_foreground_insensitive_backdrop_breeze'] = fg
    v['theme_header_foreground_insensitive_breeze'] = fg
    v['theme_hovering_selected_bg_color_breeze'] = mix(accent, fg, 0.30)
    v['theme_selected_bg_color_breeze'] = accent
    v['theme_selected_fg_color_breeze'] = sel_fg
    v['theme_text_color_breeze'] = fg
    v['theme_titlebar_background_backdrop_breeze'] = bg
    v['theme_titlebar_background_breeze'] = bg
    v['theme_titlebar_background_light_breeze'] = bg
    v['theme_titlebar_foreground_backdrop_breeze'] = fg
    v['theme_titlebar_foreground_breeze'] = fg
    v['theme_titlebar_foreground_insensitive_backdrop_breeze'] = fg
    v['theme_titlebar_foreground_insensitive_breeze'] = fg
    v['theme_unfocused_base_color_breeze'] = base
    v['theme_unfocused_bg_color_breeze'] = bg
    v['theme_unfocused_fg_color_breeze'] = fg
    v['theme_unfocused_selected_bg_color_alt_breeze'] = mix(bg, accent, 0.38)
    v['theme_unfocused_selected_bg_color_breeze'] = mix(bg, accent, 0.38)
    v['theme_unfocused_selected_fg_color_breeze'] = fg
    v['theme_unfocused_text_color_breeze'] = fg
    v['theme_unfocused_view_bg_color_breeze'] = bg
    v['theme_unfocused_view_text_color_breeze'] = ins_base_fg
    v['theme_view_active_decoration_color_breeze'] = mix(bg, accent, 0.45)
    v['theme_view_hover_decoration_color_breeze'] = mix(bg, accent, 0.45)
    v['tooltip_background_breeze'] = mix(bg, fg, 0.05)
    v['tooltip_border_breeze'] = mix(bg, fg, 0.32)
    v['tooltip_text_breeze'] = fg
    v['unfocused_borders_breeze'] = mix(bg, fg, 0.18)
    v['unfocused_insensitive_borders_breeze'] = mix(bg, fg, 0.13)
    v['warning_color_backdrop_breeze'] = warning
    v['warning_color_breeze'] = warning
    v['warning_color_insensitive_backdrop_breeze'] = mix(bg, warning, 0.50)
    v['warning_color_insensitive_breeze'] = mix(bg, warning, 0.50)
    for k in VAR_ORDER:
        assert k in v, 'missing breeze var: ' + k
    return v


def ensure_settings_ini(path):
    try:
        with open(path) as f:
            lines = f.read().splitlines()
    except OSError:
        lines = ['[Settings]']
    out = []
    seen_settings = False
    done = False
    for ln in lines:
        s = ln.strip()
        if s == '[Settings]':
            seen_settings = True
            out.append(ln)
            continue
        if s.startswith('gtk-theme-name'):
            out.append('gtk-theme-name=hud-breeze')
            done = True
            continue
        out.append(ln)
    if not done:
        if seen_settings:
            try:
                idx = out.index('[Settings]')
            except ValueError:
                idx = next((i for i, l in enumerate(out) if l.strip() == '[Settings]'), None)
            if idx is not None:
                out.insert(idx + 1, 'gtk-theme-name=hud-breeze')
            else:
                out.insert(0, 'gtk-theme-name=hud-breeze')
        else:
            out = ['[Settings]', 'gtk-theme-name=hud-breeze'] + out
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    with open(path, 'w') as f:
        f.write('\n'.join(out) + '\n')


bg, fg, acc = parse_hex(sys.argv[1]), parse_hex(sys.argv[2]), parse_hex(sys.argv[3])
dark = sys.argv[4] == 'true'
vars = build_vars(bg, fg, acc, dark)
css = '/* generated by theme-gtk-sync.py — do not edit by hand */\n'
for k in VAR_ORDER:
    css += '@define-color %s %s;\n' % (k, to_hex(vars[k]))
home = os.environ['HOME']
for sub in ('gtk-3.0', 'gtk-4.0'):
    d = os.path.join(home, '.local/share/themes/hud-breeze', sub)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, 'colors.css'), 'w') as f:
        f.write(css)
    ensure_settings_ini(os.path.join(home, '.config', sub, 'settings.ini'))
print('hud-breeze colors written (%s)' % ('dark' if dark else 'light'))
PYEOF
)
if [ $? -ne 0 ]; then
    echo "   ( GTK 配色生成失败：$GTK_OUT )"
    _debug "gtk failed: $GTK_OUT"
else
    echo "   GTK 配色 -> ~/.local/share/themes/hud-breeze/gtk-{3.0,4.0}/colors.css"
fi
# gsettings：失败只告警，不致命（与 huehub 的 set_gsettings_theme 一致）
timeout 10 gsettings set org.gnome.desktop.interface gtk-theme hud-breeze >/dev/null 2>&1 \
    || echo "   ( GTK 主题 gsettings 设置跳过)"

# --- KDE (MaterialYou .colors)：按 huehub roles.rs + scheme_file.rs 生成 ---
# 两昼夜的 .colors（及 2.colors 副本、darker-titlebar 变体）共 8 个文件，
# 写 ~/.local/share/color-schemes/；再调 plasma-apply-colorscheme 应用当前昼夜
#（先 2.colors、再主文件），并把所用文件的 SHA-1 写进 kdeglobals 的 ColorSchemeHash。
# 另一昼夜取色失败时只生成当前昼夜那套，沿用磁盘上另一套旧文件。
# plasma-apply-colorscheme 是 Qt GUI 应用：无 display 时按 huehub distribute.rs
# 的做法走 QT_QPA_PLATFORM=offscreen，而不是跳过。
KDE_OUT=$(python3 - "$DAY_BG" "$DAY_FG" "$DAY_ACCENT" "$NIGHT_BG" "$NIGHT_FG" "$NIGHT_ACCENT" <<'PYEOF' 2>&1
import os
import sys
import colorsys


def rhe(x):
    return int(round(x))  # Python round() 即 round-half-even，与 Rust 一致


def clamp255(v):
    return max(0, min(255, v))


def parse_hex(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def to_hex(c):
    return '#%02x%02x%02x' % c


def to_argb(c):
    return '#ff%02x%02x%02x' % c


def to_csv(c):
    return '%d,%d,%d' % c


def mix(c1, c2, t):
    return tuple(clamp255(rhe(a * (1 - t) + b * t)) for a, b in zip(c1, c2))


def to_hls(c):
    r, g, b = (v / 255 for v in c)
    return colorsys.rgb_to_hls(r, g, b)


def from_hls(h, l, s):
    r, g, b = colorsys.hls_to_rgb(h, l, s)
    return (clamp255(rhe(r * 255)), clamp255(rhe(g * 255)), clamp255(rhe(b * 255)))


WHITE = (255, 255, 255)
BLACK = (0, 0, 0)


def roles_for(bg, fg, accent, light):
    primary = accent
    if light:
        view_bg = mix(bg, WHITE, 0.35)
        window_bg = mix(bg, fg, 0.04)
        button_bg = mix(bg, fg, 0.09)
        button_alt_bg = mix(bg, fg, 0.16)
    else:
        view_bg = mix(bg, BLACK, 0.25)
        window_bg = mix(bg, fg, 0.04)
        button_bg = mix(bg, fg, 0.10)
        button_alt_bg = mix(bg, fg, 0.18)
    on_primary = mix(primary, WHITE, 0.85) if light else mix(primary, BLACK, 0.80)
    primary_hover = mix(primary, window_bg, 0.85) if light else mix(primary, window_bg, 0.60)
    on_surface = mix(fg, bg, 0.08)
    on_surface_variant = mix(fg, bg, 0.25)
    inactive_fg = mix(fg, bg, 0.40)
    active_fg = mix(fg, BLACK, 0.75) if light else mix(fg, WHITE, 0.85)
    if light:
        link = parse_hex('#006787')
        neg, pos, vis = parse_hex('#B12F0F'), parse_hex('#006F1E'), parse_hex('#913E8B')
        sel_link, sel_neg, sel_pos, sel_vis = (parse_hex('#62C1EC'), parse_hex('#FD6441'),
                                                parse_hex('#94F992'), parse_hex('#FE9DF1'))
    else:
        link = parse_hex('#45A8D2')
        neg, pos, vis = parse_hex('#FF7352'), parse_hex('#50B254'), parse_hex('#D97DCF')
        sel_link, sel_neg, sel_pos, sel_vis = (parse_hex('#1189B1'), parse_hex('#9C1F00'),
                                                parse_hex('#0E7C25'), parse_hex('#752471'))
    # Neutral 跟 accent 走（同色相/饱和度，明度按角色定），不再是固定橙色
    h, _l, s = to_hls(primary)
    if light:
        neu = from_hls(h, 0.25, s)
        sel_neu = from_hls(h, 0.85, s)
    else:
        neu = from_hls(h, 0.75, s)
        sel_neu = from_hls(h, 0.80, s)
    return dict(primary=primary, on_primary=on_primary, primary_hover=primary_hover,
                view_bg=view_bg, window_bg=window_bg, button_bg=button_bg,
                button_alt_bg=button_alt_bg, on_surface=on_surface,
                on_surface_variant=on_surface_variant, inactive_fg=inactive_fg,
                active_fg=active_fg, link=link, neg=neg, neu=neu, pos=pos, vis=vis,
                sel_link=sel_link, sel_neg=sel_neg, sel_neu=sel_neu, sel_pos=sel_pos,
                sel_vis=sel_vis)


def write_section(out, header, bg_alt, bg, focus, hover, fg_active, fg_inactive,
                  link, neg, neu, fg_normal, pos, vis, hover_comment, normal_comment):
    out.append(header)
    out.append('BackgroundAlternate=%s' % to_hex(bg_alt))
    out.append('BackgroundNormal=%s' % to_hex(bg))
    out.append('DecorationFocus=%s' % to_hex(focus))
    if hover_comment:
        out.append('#-----------------------------------------------')
    out.append('DecorationHover=%s' % to_hex(hover))
    out.append('ForegroundActive=%s' % to_hex(fg_active))
    out.append('ForegroundInactive=%s' % to_hex(fg_inactive))
    out.append('ForegroundLink=%s' % to_hex(link))
    out.append('ForegroundNegative=%s' % to_hex(neg))
    out.append('ForegroundNeutral=%s' % to_hex(neu))
    if normal_comment:
        out.append('#--- Window titles, context icons')
    out.append('ForegroundNormal=%s' % to_hex(fg_normal))
    out.append('ForegroundPositive=%s' % to_hex(pos))
    out.append('ForegroundVisited=%s' % to_hex(vis))
    out.append('')


def render_scheme(scheme_id, name, r, light, darker_titlebar):
    header_bg = r['view_bg'] if darker_titlebar else r['window_bg']
    out = []
    out.append('[ColorEffects:Disabled]')
    out.append('Color=%s' % to_hex(r['window_bg']))
    out.append('ColorAmount=0.5\nColorEffect=3\nContrastAmount=0\nContrastEffect=0\nIntensityAmount=0\nIntensityEffect=0\n')
    out.append('[ColorEffects:Inactive]')
    out.append('ChangeSelectionColor=true')
    out.append('Color=%s' % ('#ffffff' if light else '#000000'))
    out.append('ColorAmount=0.025\nColorEffect=0\nContrastAmount=0.1\nContrastEffect=0')
    out.append('Enable=%s' % ('false' if light else 'true'))
    out.append('IntensityAmount=0\nIntensityEffect=0\n')

    def sec(header, bg_alt, bg, focus, hover, fg_active, fg_inactive, link, fg_normal,
            hover_comment=False, normal_comment=False):
        write_section(out, header, bg_alt, bg, focus, hover, fg_active, fg_inactive,
                      link, r['neg'], r['neu'], fg_normal, r['pos'], r['vis'],
                      hover_comment, normal_comment)

    sec('[Colors:Button]', r['button_alt_bg'], r['button_bg'], r['primary'], r['primary'],
        r['on_surface'], r['inactive_fg'], r['link'], r['on_surface'])
    sec('[Colors:Complementary]', r['view_bg'], r['window_bg'], r['primary'], r['primary'],
        r['active_fg'], r['inactive_fg'], r['link'], r['on_surface_variant'])
    sec('[Colors:Header]', r['window_bg'], header_bg, r['primary'], r['primary'],
        r['active_fg'], r['inactive_fg'], r['link'], r['on_surface_variant'])
    sec('[Colors:Header][Inactive]', r['window_bg'], header_bg, r['primary'], r['primary'],
        r['active_fg'], r['inactive_fg'], r['link'], r['on_surface_variant'])
    write_section(out, '[Colors:Selection]', r['primary'], r['primary'], r['primary'],
                  r['primary_hover'], r['on_primary'], r['on_primary'], r['sel_link'],
                  r['sel_neg'], r['sel_neu'], r['on_primary'], r['sel_pos'], r['sel_vis'],
                  False, False)
    sec('[Colors:Tooltip]', r['button_alt_bg'], r['window_bg'], r['primary'], r['primary'],
        r['on_surface'], r['inactive_fg'], r['link'], r['on_surface'])
    sec('[Colors:View]', r['window_bg'], r['view_bg'], r['primary'], r['primary_hover'],
        r['active_fg'], r['inactive_fg'], r['link'], r['on_surface'], hover_comment=True)
    sec('[Colors:Window]', r['button_alt_bg'], r['window_bg'], r['primary'], r['primary'],
        r['link'], r['inactive_fg'], r['link'], r['on_surface_variant'], normal_comment=True)
    out.append('[General]')
    out.append('ColorScheme=%s' % scheme_id)
    out.append('Name=%s' % name)
    out.append('shadeSortColumn=true\n')
    out.append('[KDE]')
    out.append('contrast=4')
    out.append('frameContrast=0.2\n')
    out.append('[WM]')
    out.append('activeBackground=%s' % to_argb(r['button_alt_bg']))
    out.append('activeBlend=%s' % to_csv(r['button_alt_bg']))
    out.append('activeForeground=%s' % to_hex(r['on_surface']))
    out.append('inactiveBackground=%s' % to_argb(r['primary_hover']))
    out.append('inactiveBlend=%s' % to_csv(r['primary_hover']))
    out.append('inactiveForeground=%s' % to_hex(r['on_surface_variant']))
    out.append('')
    return '\n'.join(out) + '\n'


schemes_dir = os.path.join(os.environ['HOME'], '.local/share/color-schemes')
os.makedirs(schemes_dir, exist_ok=True)
written = []
# $1-3: 浅色四色里的 bg/fg/accent；$4-6: 深色。某昼夜为空时跳过那套。
for (bg_s, fg_s, acc_s, light, base_id, base_name) in (
        (sys.argv[1], sys.argv[2], sys.argv[3], True,
         'MaterialYouLight', 'Material You Light'),
        (sys.argv[4], sys.argv[5], sys.argv[6], False,
         'MaterialYouDark', 'Material You dark')):
    if not bg_s:
        continue
    r = roles_for(parse_hex(bg_s), parse_hex(fg_s), parse_hex(acc_s), light)
    main = render_scheme(base_id, base_name, r, light, False)
    dt = render_scheme(base_id + '_darker_titlebar', base_name + ' (darker titlebar)',
                       r, light, True)
    for fname, text in ((base_id + '.colors', main), (base_id + '2.colors', main),
                        (base_id + '_darker_titlebar.colors', dt),
                        (base_id + '_darker_titlebar2.colors', dt)):
        with open(os.path.join(schemes_dir, fname), 'w') as f:
            f.write(text)
        written.append(fname)
print('wrote ' + ' '.join(written))
PYEOF
)
if [ $? -ne 0 ]; then
    echo "   ( KDE .colors 生成失败：$KDE_OUT )"
    _debug "kde generate failed: $KDE_OUT"
else
    echo "   KDE 配色 -> ~/.local/share/color-schemes/MaterialYou{Light,Dark}.colors（+ 2.colors 与 darker-titlebar 变体）"
fi
if $THEME_NIGHT; then KDE_APPLY_BASE="MaterialYouDark"; else KDE_APPLY_BASE="MaterialYouLight"; fi
if [ -f "$HOME/.local/share/color-schemes/$KDE_APPLY_BASE.colors" ] && command -v plasma-apply-colorscheme &>/dev/null; then
    _kde_apply() {  # $1: 文件；无 display 时走 offscreen（huehub distribute.rs 同款判断）
        if [ -z "${QT_QPA_PLATFORM:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ] && [ -z "${DISPLAY:-}" ]; then
            QT_QPA_PLATFORM=offscreen plasma-apply-colorscheme "$1" >/dev/null 2>&1
        else
            plasma-apply-colorscheme "$1" >/dev/null 2>&1
        fi
    }
    KDE_APPLY_OK=true
    _kde_apply "$HOME/.local/share/color-schemes/${KDE_APPLY_BASE}2.colors" || KDE_APPLY_OK=false
    if $KDE_APPLY_OK; then
        _kde_apply "$HOME/.local/share/color-schemes/$KDE_APPLY_BASE.colors" || KDE_APPLY_OK=false
    fi
    if $KDE_APPLY_OK; then
        KDE_HASH=$(sha1sum "$HOME/.local/share/color-schemes/$KDE_APPLY_BASE.colors" | cut -d' ' -f1)
        if kwriteconfig6 --group General --key ColorSchemeHash "$KDE_HASH" >/dev/null 2>&1; then
            echo "   KDE 配色已应用 ($KDE_APPLY_BASE, hash $KDE_HASH)"
        else
            echo "   ( KDE ColorSchemeHash 写入失败，配色已应用 )"
        fi
    else
        echo "   ( KDE 配色应用失败，.colors 文件已生成，可手动应用 )"
    fi
elif ! command -v plasma-apply-colorscheme &>/dev/null; then
    echo "   ( 未找到 plasma-apply-colorscheme，跳过 KDE 应用 )"
fi

# --- A. Niri (color-niri.kdl) ---
# 边框走 ACCENT；阴影用深黑固定色压出厚重感，不再随主题变；
# 主配置只留几何（on/softness/spread/offset），颜色全走这里，避免重复定义覆盖。
STAGE_LIST+=("$TARGET_DIR/color-niri.kdl")
cat <<EOF > "$(stage_of "$TARGET_DIR/color-niri.kdl")"
layout {
    focus-ring {
        active-color "$ACCENT"
        inactive-color "$MUTED"
    }
    shadow {
        color "#00000099"
    }
}
EOF
echo "   Niri 配色 -> $TARGET_DIR/color-niri.kdl"
# 注：主配置用 include optional=true 引用本文件，缺失只告警；
# 生成后 niri watcher 自动重载，无需 sed 挂钩。

# --- B. Waybar (color-waybar.css) ---
# GLib >= 2.89 按"软链接展开后的真实路径"解析 @import，旧版按加载路径解析。
# 若两者不一致（配置目录为软链接部署，如 stow），运行时在真实路径侧
# 自动维护一个指向真实配色目录的桥接软链接，使两种解析汇聚于同一文件。
# 直写 stow 链接的 waybar 真实目录，style.css 同目录即热重载
# 模板重写（仿 starship）：style_base.css（仓库模板）+ 配色 -> style.css
# 优先 stow 链接的真实目录，否则 ~/.config/waybar
WAYBAR_DIR="$(dirname "$(realpath "$HOME/.config/waybar/style.css" 2>/dev/null)")"
[ -z "$WAYBAR_DIR" ] && WAYBAR_DIR="$HOME/.config/waybar"
cat <<EOF > "$WAYBAR_DIR/color-waybar.css"
@define-color bg $BG;
@define-color fg $FG;
@define-color accent $ACCENT;
@define-color muted $MUTED;
EOF
# 用模板重写 style.css 实体（写入即 CLOSE_WRITE，waybar reload_style_on_change 原生热重载）
STYLE_BASE="$WAYBAR_DIR/style_base.css"
if [ -f "$STYLE_BASE" ]; then
    cat "$STYLE_BASE" > "$HOME/.config/waybar/style.css"
    echo "   Waybar style.css 已由模板重写 -> $HOME/.config/waybar/style.css"
fi
echo "   Waybar 配色 -> $WAYBAR_DIR/color-waybar.css"

# --- C. Rofi (color-rofi.rasi) ---
STAGE_LIST+=("$TARGET_DIR/color-rofi.rasi")
cat <<EOF > "$(stage_of "$TARGET_DIR/color-rofi.rasi")"
* { bg: $BG; fg: $FG; accent: $ACCENT; muted: $MUTED; }
EOF
echo "   Rofi 配色 -> $TARGET_DIR/color-rofi.rasi"

# --- D. Cava (Fedora 独有) ---
mkdir -p ~/.config/cava
cat <<EOF > ~/.config/cava/config
[input]
method = pulse
source = auto
[color]
background = '$BG'
foreground = '$ACCENT'
EOF
echo "   Cava 配色 -> ~/.config/cava/config"

# --- E. Mako (完整主题：全局样式在前，条件段在后) ---
mkdir -p ~/.config/mako
cat <<EOF > ~/.config/mako/config
background-color=$BG
text-color=$FG
border-color=$ACCENT
progress-color=over $ACCENT
border-size=2
border-radius=9
padding=12
margin=18
font=JetBrainsMono Nerd Font 11
default-timeout=5000
max-visible=5

[urgency=low]
border-color=$MUTED
default-timeout=3000

[urgency=critical]
border-color=$FG
background-color=$ACCENT
text-color=$BG
default-timeout=0

[summary="本地系统消息服务"]
invisible=1
EOF
echo "   Mako 主题 -> ~/.config/mako/config"


# --- F. Neovim (Fedora 独有) ---
mkdir -p ~/.config/nvim/lua/utils
cat <<EOF > ~/.config/nvim/lua/utils/theme_colors.lua
local M = {}
M.bg = "$BG"; M.fg = "$FG"; M.accent = "$ACCENT"; M.muted = "$MUTED"
return M
EOF
echo "   Neovim 配色 -> ~/.config/nvim/lua/utils/theme_colors.lua"

# --- G. Starship (归档至中央缓存) ---
echo "正在为 Starship 分发色彩切片..."

STAGE_LIST+=("$TARGET_DIR/color-starship.toml")
cat << EOF > "$(stage_of "$TARGET_DIR/color-starship.toml")"
[palettes.hellwal]
bg = "$BG"
fg = "$FG"
accent = "$ACCENT"
muted = "$MUTED"
color0 = "$COLOR0"
color1 = "$COLOR1"
color2 = "$COLOR2"
color3 = "$COLOR3"
color4 = "$COLOR4"
color5 = "$COLOR5"
color6 = "$COLOR6"
color7 = "$COLOR7"
EOF

# 每次换壁纸，永远用干净的 base 模板去拼接颜色，生成最终的 starship.toml
# 优先级: 仓库模板 > 系统配置模板 > by-mgr 本地模板
STARSHIP_BASE=""
if [ -f "$HOME/.config/starship_base.toml" ]; then
    STARSHIP_BASE="$HOME/.config/starship_base.toml"
elif [ -f "$STARSHIP_BASE_TPL" ]; then
    STARSHIP_BASE="$STARSHIP_BASE_TPL"
fi

if [ -f "$STARSHIP_BASE" ]; then
    cat "$STARSHIP_BASE" "$(stage_of "$TARGET_DIR/color-starship.toml")" > "$HOME/.config/starship.toml"
    echo "   Starship 配色 -> ~/.config/starship.toml (模板拼接)"
else
    echo "   未找到 starship_base.toml，跳过 Starship 配色"
fi

# --- H. Mako 配色切片（仅存档；最终主题由 E 段完整生成） ---
STAGE_LIST+=("$TARGET_DIR/color-mako.conf")
cat << EOF > "$(stage_of "$TARGET_DIR/color-mako.conf")"
background-color=$BG
text-color=$FG
border-color=$MUTED
progress-color=over $ACCENT
EOF
echo "   Mako 配色切片 -> $TARGET_DIR/color-mako.conf"

# --- I. Hyprlock (Fedora 独有) ---
mkdir -p ~/.config/hypr

# 动态获取屏幕列表 + 焦点屏幕（niri），密码框只在焦点屏生成
HPR_MONITORS=$(niri msg outputs 2>/dev/null | grep 'Output "' | sed 's/.*(\([^)]*\))/\1/' | sort -u)
[ -z "$HPR_MONITORS" ] && HPR_MONITORS="eDP-1"
FOCUS_MONITOR=$(niri msg focused-output 2>/dev/null | sed -n 's/.*(\([^)]*\))/\1/p' | head -1)
[ -z "$FOCUS_MONITOR" ] && FOCUS_MONITOR="eDP-1"

echo "# 由 theme-sync.sh 自动生成（多屏动态，密码框仅在焦点屏）" > ~/.config/hypr/hyprlock.conf
echo "" >> ~/.config/hypr/hyprlock.conf
for mon in $HPR_MONITORS; do
cat >> ~/.config/hypr/hyprlock.conf <<HYPLOCK
# 背景: $mon
background {
    monitor = $mon
    path = $WALLPAPER
    blur_passes = 3
    blur_size = 8
}
HYPLOCK
  if [ "$mon" = "$FOCUS_MONITOR" ]; then
cat >> ~/.config/hypr/hyprlock.conf <<HYPLOCK
# 密码输入框（焦点屏）: $mon
input-field {
    monitor = $mon
    size = 250, 50
    outline_thickness = 2
    dots_size = 0.2
    dots_spacing = 0.6
    dots_center = true
    outer_color = rgb(${ACCENT:1})
    inner_color = rgb(${BG:1})
    font_color = rgb(${FG:1})
    fade_on_empty = false
    placeholder_text = <i>Password...</i>
    hide_input = false
    position = 0, -100
    halign = center
    valign = center
}
HYPLOCK
  fi
cat >> ~/.config/hypr/hyprlock.conf <<HYPLOCK
# 时间: $mon
label {
    monitor = $mon
    text = cmd[update:1000] echo "<b><big> \$(date +"%H:%M") </big></b>"
    color = rgb(${FG:1})
    font_size = 94
    font_family = JetBrainsMono Nerd Font
    position = 0, 100
    halign = center
    valign = center
}

# 日期: $mon
label {
    monitor = $mon
    text = cmd[update:60] echo "<b>\$(date +"%Y 年 %m 月 %d 日  %A")</b>"
    color = rgb(${MUTED:1})
    font_size = 18
    font_family = JetBrainsMono Nerd Font
    position = 0, 20
    halign = center
    valign = center
}

HYPLOCK
done
echo "   Hyprlock 配色 -> ~/.config/hypr/hyprlock.conf"

# --- I. Kitty (color-kitty.conf) ---
# 日间底用 KITTY_BG（留 45% 壁纸主色），夜间回落 $BG；
# 对比度兜底见下方 kitty-guard：浅色底永远保留、不回退黑底；只调看不清的色。
# 前景按 WCAG AA 4.5:1；色号按图形/大字 3:1。低于下限才调，高于下限的一律不动、
# 绝不往回减淡；先等比压暗、压暗够不到再等比提亮（色相不变，只动明度），
# 调到刚好进下限就停，用最小改动量。
STAGE_LIST+=("$TARGET_DIR/color-kitty.conf")
cat <<EOF > "$(stage_of "$TARGET_DIR/color-kitty.conf")"
# Kitty color scheme - generated by theme-sync.sh
foreground $FG
background ${KITTY_BG:-$BG}
cursor $ACCENT
selection_foreground ${KITTY_BG:-$BG}
selection_background $ACCENT
EOF

echo "$JSON_DATA" | jq -r '.colors | to_entries[] | "\(.key) \(.value)"' >> "$(stage_of "$TARGET_DIR/color-kitty.conf")"
# 对比度兜底（kitty-guard，昼夜都跑）：只调看不清的色，保色相。
# 前景下限 4.5:1；色号下限 3:1；光标按前景下限。先试压暗、再试提亮，
# 两边都够不到取对比度高的那端；达标的原样不动，绝不回退黑底。
GUARD_SUM=$(python3 - "$(stage_of "$TARGET_DIR/color-kitty.conf")" <<'PYEOF' 2>/dev/null
import sys

# 下限：前景 4.5:1（WCAG AA，舒适区约 5:1）；色号 3:1（图形/大字）；光标同前景。
# 只调低于下限、真正看不清的色；达标的原样不动，绝不往回减淡。
FG_FLOOR = 4.5
PAL_FLOOR = 3.0

def lum(h):
    h = h.lstrip('#')
    f = lambda c: c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (f(int(h[i:i + 2], 16) / 255) for i in (0, 2, 4))
    return 0.2126 * r + 0.7152 * g + 0.0722 * b

def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)

def darken(c, t):
    # 等比压暗：RGB 各通道同比例缩小，色相/色度比不变，只降明度。
    h = c.lstrip('#')
    return '#' + ''.join(f'{round(int(h[i:i + 2], 16) * (1 - t)):02x}' for i in (0, 2, 4))

def lighten(c, t):
    # 等比提亮：往白里混，色相不变，只升明度（深底用）。
    h = c.lstrip('#')
    return '#' + ''.join(f'{round(int(h[i:i + 2], 16) * (1 - t) + 255 * t):02x}' for i in (0, 2, 4))

def guard(c, bg, floor):
    """低于 floor 才调：先试压暗（浅底，旧行为不变），再试提亮（深底）；
    两边都够不到取对比度高的那端，绝不回退近黑。步进 0.005。
    已达标的原样返回。返回 (颜色, 对比度, 是否改动)。"""
    r0 = ratio(c, bg)
    if r0 >= floor:
        return c, r0, False
    for i in range(1, 200):
        t = i * 0.005
        cand = darken(c, t)
        r = ratio(cand, bg)
        if r >= floor:
            return cand, r, True
    for i in range(1, 200):
        t = i * 0.005
        cand = lighten(c, t)
        r = ratio(cand, bg)
        if r >= floor:
            return cand, r, True
    dark, light = darken(c, 0.995), lighten(c, 0.995)
    rd, rl = ratio(dark, bg), ratio(light, bg)
    if rl > rd:
        return light, rl, True
    return dark, rd, True

p = sys.argv[1]
lines = open(p).read().splitlines()
vals = {}
for ln in lines:
    parts = ln.split()
    if len(parts) == 2 and parts[1].startswith('#'):
        vals[parts[0]] = parts[1]
bg = vals.get('background', '#000000')
fg = vals.get('foreground', '#ffffff')
fg0_r = ratio(fg, bg)
new_fg, fg_r, fg_ch = guard(fg, bg, FG_FLOOR)
fixed, pal_rs, pal_before, changed = {}, {}, {}, []
for k, v in vals.items():
    if k.startswith('color'):
        pal_before[k] = (v, ratio(v, bg))
        fixed[k], pal_rs[k], ch = guard(v, bg, PAL_FLOOR)
        if ch:
            changed.append(k)
fixed['foreground'] = new_fg
fixed['background'] = bg
acc = vals.get('cursor', new_fg)
acc0_r = ratio(acc, bg)
new_acc, acc_r, acc_ch = guard(acc, bg, FG_FLOOR)
fixed['cursor'] = new_acc
fixed['selection_foreground'] = bg
fixed['selection_background'] = new_fg
out = []
for ln in lines:
    parts = ln.split()
    if len(parts) == 2 and parts[0] in fixed:
        out.append(f'{parts[0]} {fixed[parts[0]]}')
    else:
        out.append(ln)
out.append(f'# 对比度兜底：前景 {fg_r:.1f}:1、调色板 {min(pal_rs.values()):.1f}~{max(pal_rs.values()):.1f}:1（只调看不清的色，保色相；深底提亮、浅底压暗）')
open(p, 'w').write('\n'.join(out) + '\n')
detail = ' '.join(f'{k}:{pal_before[k][0]}{pal_before[k][1]:.2f}->{fixed[k]}{pal_rs[k]:.2f}' for k in changed)
print(f'fg={fg} {fg0_r:.2f}->{new_fg} {fg_r:.2f} ch={int(fg_ch)} cursor={acc} {acc0_r:.2f}->{new_acc} {acc_r:.2f} ch={int(acc_ch)} pal_min={min(pal_rs.values()):.2f} pal_max={max(pal_rs.values()):.2f} changed={len(changed)} {detail}')
PYEOF
)
[ -n "$GUARD_SUM" ] && _debug "kitty contrast guard: $GUARD_SUM"
if [ -z "$GUARD_SUM" ]; then echo -e "\033[0;33mkitty 对比度兜底未执行（python 异常），配色未校正\033[0m"; fi
echo "   Kitty 配色 -> $TARGET_DIR/color-kitty.conf"

# 整批提交：color-* 在信号段之前统一上位（palette 已在第 2 段末单独提交）
commit_staged

# 收尾：中央库与 waybar 落盘一致性校验 + 释放串行锁
PB=$(grep -oP '^BG="\K[^"]+' "$PALETTE_FILE" 2>/dev/null); WB=$(grep -oP '@define-color bg \K[^;]+' "$WAYBAR_DIR/color-waybar.css" 2>/dev/null)
[ -n "$PB" ] && [ "$PB" = "$WB" ] && echo "   中央库校验一致 ($PB)" || echo -e "   \033[0;33m中央库与 waybar 待对齐，见上文各段输出\033[0m"
exec 9>&-

# ==========================================
# 4. 信号弹：强制引发热重载
# ==========================================
if [ -n "$WAYLAND_DISPLAY" ]; then
    echo ">> 检测到 Wayland 环境，正在热重载桌面组件..."
    
    # 1. 刷新 Niri 自身边框颜色：曾实测阻塞 3.7s，扔后台不等，
    # 边框晚两秒跟上没人盯着看
    (timeout 10 niri msg action load-config-file >/dev/null 2>&1 &) || true
    
    # 2. 重载 Kitty（如果正在运行）：逐个 socket 显式指定。plain `kitty @ load-config`
    #    在无 TTY 的脚本里打不开 /dev/tty，会静默失败；socket 在 /tmp 下叫 kitty 或 kitty-<pid>。
    if command -v kitty &> /dev/null && pgrep -x kitty > /dev/null; then
        KITTY_RELOADED=false
        for _sock in /tmp/kitty /tmp/kitty-*; do
            [ -S "$_sock" ] || continue
            if kitty @ --to "unix:$_sock" load-config 2>/dev/null; then KITTY_RELOADED=true; fi
        done
        $KITTY_RELOADED && echo "   Kitty 配置已重载"
    fi

    # 3. 信号弹方式重载 Waybar 和其他组件
    _debug "waybar pid: $(pgrep -x waybar 2>/dev/null || echo none)"
    # 3.5 重载通知配色：只找 NOTIF_MGR 正主（quickshell 系绑定 theme.* 实时跟，无需重载）
    case "$NOTIF_MGR" in
        mako) makoctl reload >/dev/null 2>&1 && echo "   ✔ Mako 配置已重载" ;;
        # quickshell 系绑定 theme.* 实时跟，无需重载；dunst 已退役
        *) _debug "notification reload skipped ($NOTIF_MGR)" ;;
    esac
    # waybar reload_style_on_change 监听 style.css 与 @import 链，color-waybar.css 直写同目录 + touch 即自动重载。
    # 只在 waybar 在跑时放信号弹（配色文件照写，切回去即时可用）。
    if [ "$BAR" = waybar ]; then
        touch "$HOME/.config/waybar/style.css" 2>/dev/null || true
        _debug "waybar reload via style reload_style_on_change"
    else
        _debug "waybar reload skipped (bar=$BAR)"
    fi

    # 5. GTK 应用重载：只写 colors.css 不发信号，正在跑的 GTK 应用要重启才变色；
    #    来回切一次 gtk-theme，触发它们重读主题文件。切完即回原值，无闪烁感。
    if command -v gsettings >/dev/null 2>&1; then
        _CUR_GTK_THEME=$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null | tr -d "'")
        if [ -n "$_CUR_GTK_THEME" ]; then
            gsettings set org.gnome.desktop.interface gtk-theme 'Adwaita' 2>/dev/null || true
            gsettings set org.gnome.desktop.interface gtk-theme "$_CUR_GTK_THEME" 2>/dev/null || true
            _debug "gtk theme reloaded ($_CUR_GTK_THEME)"
        fi
    fi

    echo -e "\033[0;32m桌面组件已刷新！\033[0m"
    [ "$WALLPAPER_CHANGED" = true ] && notify_once "主题同步" "配色更新完成" dialog-ok 3000
    _debug "notify-send: 配色更新完成"
else
    echo -e "\033[0;33m当前处于 TTY 环境，跳过进程热重载。\033[0m"
    [ "$WALLPAPER_CHANGED" = true ] && notify_once "主题同步" "配色文件已生成" dialog-ok 3000
fi

# 慢任务后置：fcitx 皮肤+重启又慢又闪输入法，等前端信号全发完再做
# --- J. Fcitx5 (waybar-hud 浅+深两套皮肤：读中央库 global-palette.env 重生成) ---
fcitx_full_reload() {
    if pgrep -x fcitx5 >/dev/null 2>&1; then
        fcitx5-remote -e >/dev/null 2>&1 || true
        for _ in $(seq 1 50); do
            pgrep -x fcitx5 >/dev/null 2>&1 || break
            sleep 0.1
        done
    fi
    setsid fcitx5 -d >/dev/null 2>&1 </dev/null &
    for _ in $(seq 1 30); do
        if fcitx5-remote --check >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 1
}
FCITX_CONF="$HOME/.config/fcitx5/conf/classicui.conf"
if [ -f "$FCITX_CONF" ]; then
    # fcitx5 跟随系统深浅色自动切换，脚本只确保主题名正确，不再按昼夜手动指定
    sed -i 's/^Theme=.*/Theme=hud-paper/' "$FCITX_CONF"
    sed -i 's/^DarkTheme=.*/DarkTheme=hud-paper-dark/' "$FCITX_CONF"
    sed -i 's/^UseDarkTheme=.*/UseDarkTheme=True/' "$FCITX_CONF"
fi
FCITX_SYNC="${FCITX_SYNC:-$HOME/.config/quickshell/scripts/fcitx5/sync-color.sh}"
if [ -x "$FCITX_SYNC" ]; then
    # 9>&-：断掉锁 fd 的继承。setsid 起的 fcitx5 是长驻进程，
    # 不带走 fd 9 就永久占锁（2026-09-21 实测堵死 20+ 实例）。
    WAYBAR_CSS="$WAYBAR_DIR/color-waybar.css" 9>&- bash "$FCITX_SYNC" --install \
        && echo "   Fcitx5 皮肤已跟随配色" \
        || echo "   ( Fcitx5 皮肤同步跳过)"
else
    echo "   未找到 fcitx5 皮肤生成器 ($FCITX_SYNC)，跳过 Fcitx5 配色"
fi
if [ -f "$FCITX_CONF" ]; then
    fcitx5-remote -r >/dev/null 2>&1 || true
fi
if [ "${FCITX_FULL_RELOAD:-0}" = "1" ]; then
    fcitx_full_reload || echo "   Fcitx5 完整重载失败"
fi

# 正常完成（_debug 在 DEBUG=false 时返回非零，不代表失败）
exit 0
