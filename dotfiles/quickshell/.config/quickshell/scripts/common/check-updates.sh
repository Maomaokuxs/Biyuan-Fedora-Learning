#!/bin/bash

# 1. 获取更新列表（直接问 dnf upgrade 自己要装什么，不再猜 check-update 的输出）
# 之前按「包名+版本」去重是偷懒：同一个包在不同源版本不一样时（terra 给 2.0、COPR 给 1.5），
# check-update 会列两行、去重后仍数 2，但 upgrade 只装最高的 1 个，数字还是会对不上。
# 根治办法：跑 dnf upgrade --cacheonly --assumeno 干跑，让 dnf 自己做依赖解析、自己决定装哪些，
# 计数直接读交易摘要里的「Upgrading: N packages」，清单取 Upgrading 段的新包行。
# --assumeno 只模拟、不安装；LC_ALL=C 强制英文输出，解析不随系统语言变；
# --color=never 去掉 ANSI 颜色码；--cacheonly 只读缓存、不刷元数据（元数据由 dnf-makecache-6h 定时器 6 小时刷一次）。干跑约 1 秒。
# 启动那次必须刷成功：dnf 可能被锁（dnf-makecache 在跑）或网络未就绪，单次跑失败
# 就重试。成功只看输出能不能解析，不看退出码：dnf upgrade --assumeno 有更新时
# 退出码是 1（等于“有事要装但你说了不装”，12-04 已确认、12-08 实测 28 个包时 rc=1），
# 只认 0 会把“有更新”当成失败，5 次重试全败、零输出，胶囊直接消失。真失败
# （锁、没网、dnf 挂了）的输出是空的或没有 Upgrading/Installing/Nothing to do，
# 解析不到才算失败。
UPGRADE_OUT=""
for attempt in 1 2 3 4 5; do
    UPGRADE_OUT=$(LC_ALL=C timeout 30 dnf upgrade --cacheonly --assumeno --color=never 2>/dev/null)
    if [ -n "$UPGRADE_OUT" ] && echo "$UPGRADE_OUT" | grep -qE 'Upgrading:|Installing:|Nothing to do'; then
        break
    fi
    UPGRADE_OUT=""
    [ "$attempt" -lt 5 ] && sleep 10
done
# 5 次都失败：拿上次成功的结果顶上（tooltip 标明是旧数据），别让胶囊直接消失；
# 从来没成功过才零输出（QML 见空不更新旧文案，不谎报 0）。
CACHE_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/by-mgr/updates-last.json"
if [ -z "$UPGRADE_OUT" ]; then
    if [ -f "$CACHE_FILE" ]; then
        jq '.tooltip += "\n\n（上次成功结果，可能已过期）"' "$CACHE_FILE" 2>/dev/null
        exit 0
    fi
    exit 0
fi
# 计数：交易摘要里的 Upgrading 行 + Installing 行（无更新时都没有，COUNT 为 0）。
# Installing 段必须算：内核包是 installonly（kernel/kernel-core/kernel-modules
# 系列），新版走 Installing 不走 Upgrading；只数 Upgrading 会漏掉整个内核，
# 数字比实际少、内核提醒也永远触发不了。Installing 段里还含新依赖
# （Installing dependencies 段），同样是这次升级要装的，一并算上。
COUNT=$(echo "$UPGRADE_OUT" | awk '/^ (Upgrading|Installing):/ {s+=$2} END {print s+0}')
# 清单：Upgrading / Installing / Installing dependencies 三段里以单个空格开头的
# 新包行（replacing 行是三个空格开头，已排除），重排成与原来一致的
# 「包名.架构 版本 仓库」格式，供 tooltip 与内核判断用
UPDATE_LIST=$(echo "$UPGRADE_OUT" | awk '/^Upgrading:/ || /^Installing:/ || /^Installing dependencies:/ {in_list=1; next} /^[^ ]/ && in_list {in_list=0} in_list && /^ [^ ]/ {print $1 "." $2 " " $3 " " $4}' || true)

# 2. 判断内核更新：只认真正的内核包（kernel/kernel-core/kernel-modules
# 系列/kernel-devel）。之前 grep -i "kernel" 是子串匹配，
# libreport-plugin-kerneloops、kernel-srpm-macros 这类包也会误触发。
KERNEL_UPDATE=$(echo "$UPDATE_LIST" | awk '{print $1}' | grep -E '^kernel(-core|-modules(-core|-extra)?|-devel|-debug(-core|-modules(-core|-extra)?)?)?\.')

# 3. 渲染逻辑：>50 才闪烁（many），其余 normal/kernel 不闪
if [ "$COUNT" -gt 50 ]; then
    TEXT="󰏖 $COUNT"
    ALT="many"
    TOOLTIP=$(printf "可用软件包更新（%s 个）：\n\n%s" "$COUNT" "$UPDATE_LIST")
elif [ "$COUNT" -gt 0 ]; then
    if [ -n "$KERNEL_UPDATE" ]; then
        TEXT=" $COUNT"
        ALT="kernel"
        TOOLTIP=$(printf "⚠ 重大更新提示：检测到新内核！\n\n%s" "$UPDATE_LIST")
    else
        TEXT="󰏖 $COUNT"
        ALT="normal"
        TOOLTIP=$(printf "可用软件包更新：\n\n%s" "$UPDATE_LIST")
    fi
else
    # 系统已是最新
    TEXT="󰏗 0" 
    ALT="uptodate"
    TOOLTIP="系统已是最新状态"
fi

# 4. 导出为 JSON (Waybar 格式)
CLEAN_TOOLTIP=$(echo "$TOOLTIP" | tr -d '\0' | sed 's/\x1b\[[0-9;]*m//g')

mkdir -p "$(dirname "$CACHE_FILE")"
jq -cn \
    --arg text "$TEXT" \
    --arg alt "$ALT" \
    --arg tooltip "$CLEAN_TOOLTIP" \
    --arg class "$ALT" \
    '{text: $text, alt: $alt, tooltip: $tooltip, class: $class}' | tee "$CACHE_FILE"
