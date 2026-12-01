#!/bin/bash
# theme-sync.sh — wallpaper orchestrator; color is fully owned by huehub.
#
# What this script still does:
#  - detect the wallpaper (arg > waypaper/plasma config > last-wallpaper)
#  - build the cached work thumbnail (WORK_SMALL, 1024px) huehub extracts from
#  - update last-wallpaper + waypaper config
#  - render the wallpaper via awww (unless --no-render / --preview / KDE)
#  - honor theme-engine=off (wallpaper only, no color)
#  - --preview: print the derived theme colors as JSON (via huehub), no writes
#  - call `huehub apply` (huehub extracts once, derives, and distributes to
#    KDE/GTK + all apps, then reloads). Palette selection (palette-mode /
#    selected-palette.json) is read by huehub itself.
#  - serialize concurrent runs (flock + generation id: only the latest wins)
#
# Dependencies: huehub, jq (wallpaper detect), awww, ffmpeg/PIL (thumbnail).

# 优先级隔离：最低 CPU/IO 优先级，避免取色抢占 awww 渲染（不锁核，交给调度器）
# 哨兵变量防止重执行后再次进入自身（否则无限 exec 循环）
if [ -z "$BY_MGR_NICED" ]; then
    export BY_MGR_NICED=1
    exec nice -n 19 ionice -c 3 bash "$0" "$@"
fi

# 用法: theme-sync.sh [--debug] [--no-render] [--preview] [wallpaper]
# --no-render: 调用方（如 waypaper）已自行渲染壁纸时，跳过 awww 切换动画，仅同步配色
# --preview: 干跑模式：只算最终四色，以 JSON {"bg","fg","accent","muted"}
#   打印到 stdout 就退出；不写盘、不动配色、不发通知、不渲染壁纸、不改
#   last-wallpaper / waypaper 配置。stdout 除这一行 JSON 外不输出任何内容
#   （失败时静默 exit 1）。
# 取色引擎切换：~/.config/by-mgr/theme-engine 只写一个词 wallust / hellwal / off
# （环境变量 THEME_ENGINE 优先于配置文件；缺省 wallust）。
#   wallust：默认；hellwal：旧引擎回滚；off：停用取色与分发，壁纸照常换，
#   配色文件与重载全部跳过，下次换壁纸即生效，不重启桌面。
#   --preview + off 时无颜色可算，静默 exit 1。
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
# 显式传了路径但文件不存在：直接报错退出，绝不能静默回落自动检测——
# 否则 --preview 会算出另一张图的颜色、正常模式会把当前壁纸重同步一遍，
# 调用方拿到 rc=0 却以为是这张图的结果（2026-11-29 故障注入实测）。
if [ -n "$WALLPAPER_ARG" ] && [ ! -f "$WALLPAPER_ARG" ]; then
    if ! $PREVIEW; then
        echo -e "\033[0;31m错误: 壁纸文件不存在: $WALLPAPER_ARG\033[0m"
        notify-send -i dialog-error "主题同步失败" "壁纸文件不存在" -t 5000 2>/dev/null &
    fi
    exit 1
fi
if [ -n "$WALLPAPER_ARG" ] && [ -f "$WALLPAPER_ARG" ]; then
    WALLPAPER=$(readlink -f "$WALLPAPER_ARG")
    _debug "wallpaper arg provided: $WALLPAPER_ARG"
else
    if ! $PREVIEW; then echo ">> 未提供壁纸路径，尝试自动检测..."; fi
    WALLPAPER=$(detect_wallpaper)
fi

if [ -z "$WALLPAPER" ] || [ ! -f "$WALLPAPER" ]; then
    _debug "wallpaper detected: $WALLPAPER"
    if ! $PREVIEW; then
        echo -e "\033[0;31m错误: 无法获取壁纸路径。\033[0m"
        notify-send -i dialog-error "主题同步失败" "无法获取壁纸路径" -t 5000 2>/dev/null &
    fi
    exit 1
fi

# 高分辨率优化：只解一次原图生成工作小图（最长边 1024），后续取色全用它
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
        if ! timeout 10 awww query &>/dev/null; then
            (awww-daemon >/dev/null 2>&1 & disown)
            sleep 1
        fi
        # Overview backdrop 专用实例（namespace=backdrop），缺了就兜底拉起，与主实例一起被 img -a 喂图
        if ! timeout 10 awww query --namespace backdrop &>/dev/null; then
            (awww-daemon --namespace backdrop >/dev/null 2>&1 & disown)
            sleep 1
        fi
        if [ "$WALLPAPER_CHANGED" = true ]; then
            timeout 30 awww img -a "$WALLPAPER" --transition-type random --transition-pos center --transition-duration 2
        elif ! timeout 10 awww query 2>/dev/null | grep -Fq "image: $WALLPAPER"; then
            _debug "daemon lost image across sessions, re-render"
            timeout 30 awww img -a "$WALLPAPER" --transition-type random --transition-pos center --transition-duration 2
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
# 1. 取色引擎开关与昼夜判定（配色本身全交给 huehub）
# ==========================================
# 取色引擎切换：环境变量 > 配置文件 ~/.config/by-mgr/theme-engine > 默认 wallust。
# off = 停用取色与分发：壁纸渲染照常，只跳过取色、配色文件与重载；下次换壁纸即生效。
ENGINE_CONF="$HOME/.config/by-mgr/theme-engine"
if [ -z "$THEME_ENGINE" ] && [ -f "$ENGINE_CONF" ]; then
    THEME_ENGINE=$(tr -d '[:space:]' < "$ENGINE_CONF" 2>/dev/null)
fi
THEME_ENGINE="${THEME_ENGINE:-wallust}"
if [ "$THEME_ENGINE" = "off" ]; then
    if $PREVIEW; then
        exit 1
    fi
    echo ">> 取色已停用（~/.config/by-mgr/theme-engine=off），只换壁纸不改配色"
    exit 0
fi

# 昼夜判定：wallust 的 palette 按昼夜选，huehub 的 --light/--dark 也按它走。
THEME_NIGHT=false
[ "$(timeout 5 gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null)" = "'prefer-dark'" ] && THEME_NIGHT=true
KDE_MODE="--light"
$THEME_NIGHT && KDE_MODE="--dark"
_debug "theme mode night=$THEME_NIGHT"

if ! command -v huehub &>/dev/null; then
    if ! $PREVIEW; then
        echo -e "\033[0;31mhuehub 未安装，配色未生成\033[0m"
        notify-send -i dialog-error "主题同步失败" "huehub 未安装" -t 5000 2>/dev/null &
    fi
    exit 1
fi

# --preview 干跑出口：只算最终四色并打印一行 JSON 就退出；不写盘、
# 不动配色、不发通知、不渲染壁纸（上段已跳过）、不改 last-wallpaper。
if $PREVIEW; then
    huehub palette --wallpaper "$WORK_SMALL" $KDE_MODE --theme-json 2>/dev/null
    exit $?
fi

# ==========================================
# 2. 串行化：多进程并发只让最后一次落地
# ==========================================
# 世代号：快速连点（壁纸卡连击）时只让最后一次落地。
# 慢任务在锁外并发、耗时不一，若直接串行写盘，先点的可能后写完覆盖——
# 表现为“点了蓝色最后停在粉色”。每次启动先登记世代，进锁后验旧：
# 过期直接静默退出。
mkdir -p "$HOME/.cache/by-mgr"
exec 9>"$HOME/.cache/by-mgr/theme-sync.lock"
RUN_ID="$$-$(date +%s%N)"
echo "$RUN_ID" > "$HOME/.cache/by-mgr/theme-sync.latest"
# 后到为准：锁被占说明有旧实例还在慢任务里转，干掉它们再进，
# 否则旧实例慢悠悠写完会覆盖本次结果、还多发一遍通知。
# 注意不能 pkill -f 裸匹配——自己命令行里也是裸 theme-sync.sh，会自杀；
# 白名单只放过自己($$)和直接父进程($PPID)。
if ! flock -n 9; then
    for _pid in $(pgrep -f "^bash [^ ]*/theme-sync\.sh( |$)" 2>/dev/null); do
        if [ "$_pid" != "$$" ] && [ "$_pid" != "$PPID" ]; then
            kill "$_pid" 2>/dev/null
        fi
    done
    # 最多等 120s：正常只剩可杀的 theme-sync 持有者，超时说明有外部进程占锁，
    # 大声失败而不是静默排队（之前静默排队攒了 20+ 进程还没人知道）。
    flock -w 120 9 || { echo "等待串行锁超时，放弃本次同步"; notify-send -i dialog-error "主题同步失败" "串行锁被外部占用" -t 5000 2>/dev/null & exit 1; }
fi
if [ "$(cat "$HOME/.cache/by-mgr/theme-sync.latest" 2>/dev/null)" != "$RUN_ID" ]; then
    echo "已有更新的同步请求，本次结果丢弃"
    exit 0
fi

# ==========================================
# 3. 配色：全部交给 huehub（只取一次，统一分发）
# ==========================================
# huehub apply：取色（wallust/hellwal/static）→ 昼夜推导 + 对比度守卫 →
# 写 global-palette.env → 分发 KDE/GTK + Niri/Waybar/Rofi/Cava/Mako/
# Neovim/Starship/Hyprlock/Kitty/Fcitx5 → 热重载。选色契约
# （palette-mode / selected-palette.json）由 huehub 自己读。
# 传 WORK_SMALL（工作小图，与取色同一输入，保证 KDE 与 GTK 主色一致）。
if ! $PREVIEW; then echo ">> 正在同步配色 (huehub)..."; fi
huehub apply --wallpaper "$WORK_SMALL" $KDE_MODE
HUEHUB_RC=$?
exec 9>&-
if [ "$HUEHUB_RC" -ne 0 ]; then
    echo -e "\033[0;31m配色同步失败（huehub 退出码 $HUEHUB_RC），已保留原配色。\033[0m"
    notify-send -i dialog-error "主题同步失败" "huehub 配色失败" -t 5000 2>/dev/null &
    exit 1
fi

# 正常完成（_debug 在 DEBUG=false 时返回非零，不代表失败）
exit 0
