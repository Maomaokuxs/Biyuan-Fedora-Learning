#!/bin/bash
# theme-sync.sh — 统一配色分发引擎
#
# 依赖: cargo install wallust（取色主引擎）；hellwal 保留作回滚/兜底；
# 另需 kde-material-you-colors jq libnotify awww

# 优先级隔离：最低 CPU/IO 优先级，避免取色抢占 awww 渲染（不锁核，交给调度器）
# 哨兵变量防止重执行后再次进入自身（否则无限 exec 循环）
if [ -z "$BY_MGR_NICED" ]; then
    export BY_MGR_NICED=1
    exec nice -n 19 ionice -c 3 bash "$0" "$@"
fi

# 用法: theme-sync.sh [--debug] [--no-render] [--preview] [wallpaper]
# --no-render: 调用方（如 waypaper）已自行渲染壁纸时，跳过 awww 切换动画，仅同步配色
# --preview: 干跑模式：只跑取色 + 昼夜后处理 + 对比度守卫，算出最终四色后以
#   JSON {"bg","fg","accent","muted"} 打印到 stdout 就退出；不写盘、不动 KDE/GTK/
#   kitty/fcitx、不发通知、不渲染壁纸、不改 last-wallpaper / waypaper 配置。
#   stdout 除这一行 JSON 外不输出任何内容（失败时静默 exit 1）。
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

# 0b. 通知管理器探测：看谁真正持有 org.freedesktop.Notifications。
# mako 与 quickshell 自带中心同时只能活一个（dunst 已退役，探测保留），
# 配色分发与重载必须找对正主。返回 mako|dunst|quickshell|none。
detect_notif_manager() {
    local cmd
    cmd=$(timeout 5 busctl --user status org.freedesktop.Notifications 2>/dev/null | grep -m1 '^CommandLine=' | cut -d= -f2-)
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

# 当前接管通知总线的管理器（mako|dunst|quickshell|none），配色分发与重载找正主
NOTIF_MGR=$(detect_notif_manager)
_debug "notification manager: $NOTIF_MGR"
# 当前启用的栏（quickshell|waybar|none），重载信号只发给在跑的那个
BAR=$(detect_bar)
_debug "active bar: $BAR"

if [ -z "$WALLPAPER" ] || [ ! -f "$WALLPAPER" ]; then
    _debug "wallpaper detected: $WALLPAPER"
    if ! $PREVIEW; then
        echo -e "\033[0;31m错误: 无法获取壁纸路径。\033[0m"
        notify-send -i dialog-error "主题同步失败" "无法获取壁纸路径" -t 5000 2>/dev/null &
    fi
    exit 1
fi

# 高分辨率优化：只解一次原图生成工作小图（最长边 1024），后续 hellwal/亮度/KDE 全用它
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
# 1. 内存取色与拦截兜底
# ==========================================
if ! $PREVIEW; then echo ">> 正在分析壁纸色彩 (内存处理)..."; fi
# 取色引擎：wallust（默认）/ hellwal（回滚）。
# wallust 按昼夜选 palette（日间 light16、夜间 dark16）+ -k 对比度检查，
# 经 ~/.config/wallust/templates/hellwal.json 输出与 hellwal 同形状的 JSON，
# 下游一律不用改。回滚：THEME_ENGINE=hellwal theme-sync.sh ... 即可切回旧路；
# wallust 失败时也自动回落 hellwal。
# 昼夜判定提前：wallust 的 palette 按昼夜选，必须在取色前定下来。
THEME_NIGHT=false
[ "$(timeout 5 gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null)" = "'prefer-dark'" ] && THEME_NIGHT=true
# 取色引擎切换：环境变量 > 配置文件 ~/.config/by-mgr/theme-engine > 默认 wallust。
# 配置文件只写一个词：wallust / hellwal / off。
# off = 停用取色与分发：壁纸渲染照常，只跳过取色、配色文件与重载；下次换壁纸即生效。
ENGINE_CONF="$HOME/.config/by-mgr/theme-engine"
if [ -z "$THEME_ENGINE" ] && [ -f "$ENGINE_CONF" ]; then
    THEME_ENGINE=$(tr -d '[:space:]' < "$ENGINE_CONF" 2>/dev/null)
fi
THEME_ENGINE="${THEME_ENGINE:-wallust}"
# off 时在渲染段后、取色段前退出：壁纸已换完，配色文件与重载全部跳过。
# --preview + off：没有可算的颜色，静默 exit 1（与取色失败同口径）。
if [ "$THEME_ENGINE" = "off" ]; then
    if $PREVIEW; then
        exit 1
    fi
    echo ">> 取色已停用（~/.config/by-mgr/theme-engine=off），只换壁纸不改配色"
    exit 0
fi
# 注意：[ -x ... ] 不查 PATH，裸名 "wallust" 会被当成 ./wallust 误判为不可执行
# （2026-11-25 实测：因此静默回落 hellwal，务必解析成绝对路径）
WALLUST_BIN="$(command -v wallust 2>/dev/null || echo "$HOME/.cargo/bin/wallust")"
WALLUST_JSON="$HOME/.cache/by-mgr/wallust-palette.json"
# wallust 取色：stdout 只出 JSON（-q 压掉 ENJOY 演示；-s 不向终端广播序列，
# 与 hellwal --preview 时 --skip-term-colors 对等；正常模式的 kitty 重载在后段接管）。
# 模板落盘后立即拷到临时文件再读，避免并发实例共用同一目标文件时互相覆盖。
get_palette_json() {
    local img="$1" pal tmp
    if $THEME_NIGHT; then pal="dark16"; else pal="light16"; fi
    if [ "$THEME_ENGINE" = "wallust" ]; then
        if [ -x "$WALLUST_BIN" ]; then
            tmp=$(mktemp /tmp/by-mgr-wallust-XXXXXX.json)
            # 先删旧模板输出：wallust 失败时不会清空它，上一张壁纸的 JSON 残留
            # 会被当成本次成功（2026-11-29 故障注入实测：坏图返回旧色、rc=0）。
            # 只认本次运行新写出的文件，且以退出码为准；失败则回落 hellwal。
            rm -f "$WALLUST_JSON"
            timeout 30 "$WALLUST_BIN" run -q -s -b resized -c salience -p "$pal" -k -w "$img" >/dev/null 2>&1
            if [ $? -eq 0 ] && [ -s "$WALLUST_JSON" ]; then cp -f "$WALLUST_JSON" "$tmp" 2>/dev/null; fi
            if [ -s "$tmp" ] && jq -e '.colors.color0 and .special.background and .special.foreground' "$tmp" >/dev/null 2>&1; then
                cat "$tmp"; rm -f "$tmp"; return 0
            fi
            rm -f "$tmp"
            _debug "wallust failed for $img, falling back to hellwal"
        else
            _debug "wallust binary not executable ($WALLUST_BIN), falling back to hellwal"
        fi
    fi
    # hellwal 旧路（回滚/兜底）：--preview 时跳过终端调色板广播
    # （hellwal 默认把调色板以 wall 广播出去，kded6 的 kwrited 会转成提示音；
    # 预览只是算算色，不需要发声；正常换壁纸保留广播）。
    if $PREVIEW; then
        timeout 30 hellwal --skip-term-colors -i "$img" -j 2>/dev/null
    else
        timeout 30 hellwal -i "$img" -j 2>/dev/null
    fi
}
# hellwal 的解码器不支持 webp/avif，且扩展名经常是伪装的（png 实为 webp 等）。
# 策略：先直接解码，失败则无条件用 ffmpeg 转码为 png 后重试。
convert_to_png() {
    local src="$1" dst="$2"
    command -v ffmpeg &>/dev/null && timeout 30 ffmpeg -y -loglevel error -i "$src" -frames:v 1 "$dst" 2>/dev/null && [ -s "$dst" ]
}

JSON_DATA=$(get_palette_json "$WORK_SMALL")
if [ -z "$JSON_DATA" ] && [ "$WORK_SMALL" != "$WALLPAPER" ]; then
    _debug "small image decode failed, retry original"
    JSON_DATA=$(get_palette_json "$WALLPAPER")
fi
if [ -z "$JSON_DATA" ]; then
    _debug "direct decode failed, converting via ffmpeg"
    TMP_PNG=$(mktemp /tmp/by-mgr-XXXXXX.png)
    if convert_to_png "$WALLPAPER" "$TMP_PNG"; then
        JSON_DATA=$(get_palette_json "$TMP_PNG")
    fi
    [ -n "$TMP_PNG" ] && rm -f "$TMP_PNG"
fi
_debug "palette engine=$THEME_ENGINE returned $(echo $JSON_DATA | wc -c) bytes"

if [ -z "$JSON_DATA" ]; then
    if ! $PREVIEW; then
        echo -e "\033[0;31m取色失败：wallust/hellwal 均无法解析该壁纸（格式不支持或文件损坏），已保留原配色。\033[0m"
        notify-send -i dialog-error "主题同步失败" "取色失败: $(basename "$WALLPAPER")" -t 5000 2>/dev/null &
    fi
    exit 1
fi

BG=$(echo "$JSON_DATA" | jq -r '.special.background // .colors.color0 // "#1e1e2e"')
FG=$(echo "$JSON_DATA" | jq -r '.special.foreground // .colors.color15 // "#ffffff"')
ACCENT=$(echo "$JSON_DATA" | jq -r '.colors.color4 // "#89b4fa"')
MUTED=$(echo "$JSON_DATA" | jq -r '.colors.color8 // .colors.color0 // "#45475a"')

[[ "$MUTED" == "#000000" || "$MUTED" == "#111111" ]] && MUTED="#2a2b3c"
[[ "$BG" == "#000000" || "$BG" == "#111111" ]] && BG="#1e1e2e"

# 昼夜联动：夜间用原始深色取色；日间无条件翻为浅色主题（不设亮度阈值）
# THEME_NIGHT 已在取色前判定（wallust 按昼夜选 palette），此处只打印
_debug "theme mode night=$THEME_NIGHT"
if ! $THEME_NIGHT; then
    # 日间浅色：底近白但带壁纸主色，强调直接用粉色系 color5，辅色由强调向底调和
    read AVGHEX < <(python3 - "$WORK_SMALL" <<'PY'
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
    ACCENT5=$(echo "$JSON_DATA" | jq -r '.colors.color5 // .colors.color4 // "#d8979f"')
    read BG FG ACCENT MUTED < <(python3 - "$AVGHEX" "$ACCENT5" <<'PY'
import sys, colorsys
h = sys.argv[1]
r, g, b = (int(h[i:i+2], 16) for i in (0, 2, 4))
bg = tuple(round(c*0.15 + 255*0.85) for c in (r, g, b))
# 文字：取壁纸同色相、明度 0.3 的深灰，绝不用纯黑/近黑；冲突时只调模块色
ah, _, as_ = colorsys.rgb_to_hls(r/255, g/255, b/255)
fr, fg_, fb = colorsys.hls_to_rgb(ah, 0.3, min(as_, 0.5))
fg = (round(fr*255), round(fg_*255), round(fb*255))
acc = sys.argv[2] if sys.argv[2].startswith('#') else '#d8979f'
ah = acc.lstrip('#')
acc = tuple(int(ah[i:i+2], 16) for i in (0, 2, 4))
mut = tuple(round(ac*0.5 + bc*0.5) for ac, bc in zip(acc, bg))
f = lambda t: '#%02x%02x%02x' % t
print(f(bg), f(fg), f(acc), f(mut))
PY
)
    _debug "day light theme: BG=$BG FG=$FG ACCENT=$ACCENT MUTED=$MUTED"
    # Kitty 专用底：只兑 35% 白，保留 65% 壁纸主色，半透明下仍看得出主色调
    KITTY_BG=$(python3 - "$AVGHEX" <<'PY'
import sys
h = sys.argv[1]
r, g, b = (int(h[i:i+2], 16) for i in (0, 2, 4))
print('#%02x%02x%02x' % tuple(round(c*0.65 + 255*0.35) for c in (r, g, b)))
PY
)
    _debug "kitty day bg=$KITTY_BG"
else
    read BG FG < <(python3 - "$BG" "$FG" <<'PY'
import sys

def lum(h):
    h = h.lstrip('#')
    lin = lambda c: c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (lin(int(h[i:i + 2], 16) / 255) for i in (0, 2, 4))
    return 0.2126 * r + 0.7152 * g + 0.0722 * b

def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)

def mix(c1, c2, t):
    c1, c2 = c1.lstrip('#'), c2.lstrip('#')
    return '#' + ''.join(f'{round(int(c1[i:i+2], 16) * (1-t) + int(c2[i:i+2], 16) * t):02x}' for i in (0, 2, 4))

bg, fg = sys.argv[1:3]
if lum(bg) > 0.22:
    bg = mix(bg, '#101216', 0.78)
if ratio(fg, bg) < 4.5:
    fg = '#f5f5f5' if lum(bg) < 0.4 else '#1a1a1a'
print(bg, fg)
PY
)
    _debug "night contrast theme: BG=$BG FG=$FG"
fi

if [[ ! "$BG" =~ ^# ]] || [[ ! "$ACCENT" =~ ^# ]]; then
    if ! $PREVIEW; then echo -e "\033[0;31m提取颜色失败。\033[0m"; fi
    exit 1
fi

# 对比度守卫：accent/muted 既要与背景区分，也要与文字区分
# （uptodate 等模块用色块底配文字色）；不足时分别向另一侧调和。
ADJ=$(python3 - "$BG" "$FG" "$ACCENT" "$MUTED" "$THEME_NIGHT" <<'PY'
import sys

def lum(h):
    h = h.lstrip('#')
    lin = lambda c: c/12.92 if c <= 0.03928 else ((c+0.055)/1.055)**2.4
    r, g, b = (lin(int(h[i:i+2], 16)/255) for i in (0, 2, 4))
    return 0.2126*r + 0.7152*g + 0.0722*b

def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la+0.05)/(lb+0.05)

def mix(c1, c2, t):
    c1, c2 = c1.lstrip('#'), c2.lstrip('#')
    return '#' + ''.join(f'{round(int(c1[i:i+2],16)*(1-t)+int(c2[i:i+2],16)*t):02x}' for i in (0, 2, 4))

bg, fg, acc, mut = sys.argv[1:5]
night = sys.argv[5] == 'true' if len(sys.argv) > 5 else True
for _ in range(6):
    if ratio(bg, acc) < 1.8: acc = mix(acc, fg, 0.3)
    if ratio(bg, mut) < 1.5: mut = mix(mut, fg, 0.3)
    if not night:
        if ratio(fg, acc) < 1.8: acc = mix(acc, bg, 0.3)
        if ratio(fg, mut) < 1.8: mut = mix(mut, bg, 0.3)
print(acc, mut)
PY
)
ACCENT=$(echo "$ADJ" | cut -d' ' -f1)
MUTED=$(echo "$ADJ" | cut -d' ' -f2)
_debug "contrast guard: ACCENT=$ACCENT MUTED=$MUTED"

# --preview 干跑出口：最终四色已算出（与实际应用同一段取色 + 昼夜后处理 +
# 对比度守卫），只打印这一行 JSON 到 stdout 就退出；之后 KDE/GTK/kitty/fcitx
# 分发与 global-palette.env 落盘一概不跑。
if $PREVIEW; then
    printf '{"bg":"%s","fg":"%s","accent":"%s","muted":"%s"}\n' "$BG" "$FG" "$ACCENT" "$MUTED"
    exit 0
fi

echo -e "\033[0;32m调色板生成成功！\033[0m"
_debug "colors: BG=$BG FG=$FG ACCENT=$ACCENT MUTED=$MUTED"
echo "   背景: $BG | 文字: $FG | 强调色: $ACCENT | 辅色: $MUTED"

# ==========================================
# 2. 核心：生成全系统唯一的中央色彩数据库
# ==========================================
# 串行化：曾出现多进程并发导致 palette棕/waybar灰/starship棕交错写；
# 锁只罩住落盘区（2段→J段），慢任务在锁外，不互相掐
mkdir -p "$HOME/.cache/by-mgr"
exec 9>"$HOME/.cache/by-mgr/theme-sync.lock"
# 防 fd 泄漏说明：FD_CLOEXEC 是各进程自有属性，子进程设了也管不到 bash 手里的 fd，
# 故不在此处设；所有长驻 spawn 点（J 段 fcitx5 重启、kde 后台任务、sleep 60 清理）
# 都在调用处用 9>&- 断继承——否则它们在主脚本退出后继续持有锁 fd，
# 串行锁被占满 60 秒，下一次切换要等上一轮的尾巴（2026-11-29 实测根因）。
# 世代号：快速连点（壁纸卡连击）时只让最后一次落地。
# 慢任务（ffmpeg/hellwal）在锁外并发、耗时不一，若直接串行写盘，
# 先点的可能后写完覆盖——表现为“点了蓝色最后停在粉色”。
# 每次启动先登记世代，进锁后验旧：过期直接静默退出。
RUN_ID="$$-$(date +%s%N)"
echo "$RUN_ID" > "$HOME/.cache/by-mgr/theme-sync.latest"
# 后到为准：锁被占说明有旧实例还在慢任务里转，干掉它们再进，
# 否则旧实例慢悠悠写完会覆盖本次结果、还多发一遍通知。
# 注意不能 pkill -f 裸匹配——自己命令行里也是裸 theme-sync.sh，会自杀；
# 白名单只放过自己($$)和直接父进程($PPID)。
if ! flock -n 9; then
    # 只杀真正的脚本主进程：裸匹配 theme-sync.sh 会误杀命令行里含该串的
    # 测量脚本/SSH 会话（2026-11-29 实测误杀两次），还杀不到真正占锁的
    # sleep/kde 孤儿（它们命令行里根本没有 theme-sync.sh）。
    # 锚定 ^bash <任意绝对路径>/theme-sync.sh：bash -c 包装器、ssh 命令行都不会命中。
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

# 注意：kde-material-you-colors 用 --color 直接拿 wallust 强调色当 Monet 种子，
# 不再喂图片（--file 优先于 --color，必须去掉 -f）；ACCENT 不合法时回落 -f 图片路。
# 生成 KDE 配色方案（跟随昼夜模式显式指定明暗，使 Plasma 与 GNOME 一致，避免 kded 回写 color-scheme）
# 注意：原图可达 9K，直接喂会拖慢 20 秒+甚至 OOM，先缩到 512px 再喂，并加 20 秒超时
KDE_MODE="--light"
$THEME_NIGHT && KDE_MODE="--dark"
KDE_SMALL=$(mktemp /tmp/by-mgr-kde-XXXXXX.png)
python3 - "$WORK_SMALL" "$KDE_SMALL" <<'PY' 2>/dev/null
import sys
try:
    from PIL import Image
    img = Image.open(sys.argv[1]).convert('RGB')
    img.thumbnail((512, 512))
    img.save(sys.argv[2])
except Exception:
    pass
PY
[ -s "$KDE_SMALL" ] || KDE_SMALL="$WALLPAPER"
# 种子色：优先把 wallust 强调色直接当 Monet 种子（--color）；ACCENT 不合法时回落图片路
if [[ "$ACCENT" =~ ^#[0-9A-Fa-f]{6}$ ]]; then
    KDE_SEED=(--color "$ACCENT")
else
    KDE_SEED=(-f "$KDE_SMALL")
fi
if $IN_KDE && command -v kde-material-you-colors &>/dev/null; then
    echo "正在应用 KDE Plasma Material You 配色..."
    (setsid timeout -k 5 20 kde-material-you-colors "${KDE_SEED[@]}" $KDE_MODE >/dev/null 2>&1 9>&- &)
    _debug "kde-material-you-colors called ($KDE_MODE)"
elif command -v kde-material-you-colors &>/dev/null; then
    echo "正在生成 KDE 配色方案..."
    (setsid timeout -k 5 20 kde-material-you-colors "${KDE_SEED[@]}" $KDE_MODE >/dev/null 2>&1 9>&- &)
    _debug "kde-material-you-colors (niri) called ($KDE_MODE)"
fi
if [ "$KDE_SMALL" != "$WALLPAPER" ]; then (sleep 60; rm -f "$KDE_SMALL") >/dev/null 2>&1 9>&- & fi

# ==========================================
# 3. 分发：将唯一数据源映射到各应用配置文件
# ==========================================
echo "正在为各应用分发色彩配置..."
source "$PALETTE_FILE"

# --- GTK (hud-breeze): colors generated from the central palette ---
if [ -x "$HOME/.config/niri/scripts/theme-gtk-sync.py" ]; then
    if [ "$THEME_NIGHT" = true ]; then
        "$HOME/.config/niri/scripts/theme-gtk-sync.py" --dark || true
    else
        "$HOME/.config/niri/scripts/theme-gtk-sync.py" --light || true
    fi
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
elif [ -f "$HOME/.config/by-mgr/templates/starship_base.toml" ]; then
    STARSHIP_BASE="$HOME/.config/by-mgr/templates/starship_base.toml"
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
HPR_MONITORS=$(timeout 5 niri msg outputs 2>/dev/null | grep 'Output "' | sed 's/.*(\([^)]*\))/\1/' | sort -u)
[ -z "$HPR_MONITORS" ] && HPR_MONITORS="eDP-1"
FOCUS_MONITOR=$(timeout 5 niri msg focused-output 2>/dev/null | sed -n 's/.*(\([^)]*\))/\1/p' | head -1)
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
# 前景按 WCAG AA 4.5:1（人眼舒适区约 5:1，纯黑纯白 21:1 太刺眼）；色号按图形/
# 大字 3:1。低于下限才加深，高于下限的一律不动、绝不往回减淡；加深只等比压暗
# （RGB 同比例缩小，色相不变），调到刚好进下限就停，用最小加深量。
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
# 对比度兜底（kitty-guard，昼夜都跑）：只调看不清的色，保色相加深。
# 保留原因：wallust 的 -k 只保前景/背景，16 色对实际底（日间 KITTY_BG 是
# 壁纸均值色、非 wallust 自身背景）仍可能不够，实测本壁纸仍有 8 色低于 3:1，
# 故守卫仍是最后一道；只作校验告警不够，必须真调。
# 前景下限 4.5:1；色号下限 3:1；光标按前景下限。低于下限的等比压暗到刚好达标，
# 达标的原样不动（包括 color0 这种偏高的），绝不往回减淡、绝不回退黑底。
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

def guard(c, bg, floor):
    """低于 floor 才调：等比压暗，调到刚好 >= floor 就停（步进 0.005，最小加深量）；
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
    cand = darken(c, 0.995)
    return cand, ratio(cand, bg), True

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
out.append(f'# 对比度兜底：前景 {fg_r:.1f}:1、调色板 {min(pal_rs.values()):.1f}~{max(pal_rs.values()):.1f}:1（只调看不清的色，保色相加深；浅底保留）')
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
    
    # 2. 重载 Kitty（如果正在运行）
    if command -v kitty &> /dev/null && pgrep -x kitty > /dev/null; then
        timeout 5 kitty @ load-config 2>/dev/null && echo "   Kitty 配置已重载"
    fi

    # 3. 信号弹方式重载 Waybar 和其他组件
    kill -USR1 $(pidof kitty) 2>/dev/null
    _debug "waybar pid: $(pgrep -x waybar 2>/dev/null || echo none)"
    # 3.5 重载通知配色：只找 NOTIF_MGR 正主（quickshell 系绑定 theme.* 实时跟，无需重载）
    case "$NOTIF_MGR" in
        mako) timeout 5 makoctl reload >/dev/null 2>&1 && echo "   ✔ Mako 配置已重载" ;;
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
    
    echo -e "\033[0;32m桌面组件已刷新！\033[0m"
    [ "$WALLPAPER_CHANGED" = true ] && notify-send -i dialog-ok "主题同步" "配色更新完成" -t 3000 2>/dev/null & true
    _debug "notify-send: 配色更新完成"
else
    echo -e "\033[0;33m当前处于 TTY 环境，跳过进程热重载。\033[0m"
    [ "$WALLPAPER_CHANGED" = true ] && notify-send -i dialog-ok "主题同步" "配色文件已生成" -t 3000 2>/dev/null & true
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
