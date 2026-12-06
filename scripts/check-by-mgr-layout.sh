#!/bin/bash
# scripts/check-by-mgr-layout.sh — by-mgr 运行时目录结构校验（只读，幂等）
# 用法：在仓库里跑 bash scripts/check-by-mgr-layout.sh
# 校验：新位置文件存在、旧位置不存在、代码无旧路径残留、
# 被改的 sh 通过 bash -n、weather.py 通过 py_compile、
# Rust cargo check 通过、QML 路径走 Paths.qml 单例且与改前快照只差 5 行、
# 除定义处外不得再出现写死的 .config/by-mgr（第 10 节兜底）。
# 功能测试（只读）：by-mgr where/list/verify/trash/deps、weather.conf 只读解析。
# 不覆盖：QML 真机热重载与控制中心点卡换色、切壁纸——合入 quickshell样式后由用户亲手验。
set -u
REPO_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
CFG="$HOME/.config/by-mgr"
BIN="${BY_MGR_BIN:-$REPO_DIR/src/by-mgr-rs/target/release/by-mgr}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
check_file()   { [ -f "$1" ] && ok "$2" || bad "$2（缺：$1）"; }
check_absent() { [ ! -e "$1" ] && ok "$2" || bad "$2（仍存在：$1）"; }
check_dir()    { [ -d "$1" ] && ok "$2" || bad "$2（缺：$1）"; }

echo "== 1. 新位置 =="
for f in config/weather.conf config/repos.list config/params.conf state/repo.state state/palette-mode state/selected-variant state/default-palette.json; do
    check_file "$CFG/$f" "新位置 $f"
done
for d in config state data data/backup data/trash templates niri; do
    check_dir "$CFG/$d" "目录 $d"
done

echo "== 2. 旧位置已清空 =="
for f in weather.conf repos.list repo.state palette-mode selected-variant default-palette.json; do
    check_absent "$CFG/$f" "旧位置 $f 已无"
done
for d in backup trash; do
    check_absent "$CFG/$d" "旧位置 $d/ 已无"
done

echo "== 3. 代码无旧路径残留 =="
if grep -rIn --exclude-dir=__pycache__ --exclude-dir=target --exclude='*.bak-*' --exclude='check-by-mgr-layout.sh' \
    -E '\.config/by-mgr/(weather\.conf|repos\.list|repo\.state|palette-mode|selected-variant|default-palette\.json|backup|trash)' \
    "$REPO_DIR/src" "$REPO_DIR/dotfiles" "$REPO_DIR/scripts" "$REPO_DIR/docs" > /tmp/bymgr-layout-grep.out 2>&1; then
    bad "仍有旧路径引用："; cat /tmp/bymgr-layout-grep.out
else
    ok "代码无旧路径残留"
fi

echo "== 4. shell 语法 =="
for f in dotfiles/niri/.config/niri/scripts/theme-sync.sh \
    src/by-mgr-rs/lib/utils.sh src/by-mgr-rs/lib/repo.sh src/by-mgr-rs/lib/snapshot.sh \
    src/by-mgr-rs/lib/restore.sh src/by-mgr-rs/lib/clean.sh src/by-mgr-rs/lib/deploy.sh \
    scripts/04_desktop_niri.sh; do
    bash -n "$REPO_DIR/$f" && ok "bash -n $f" || bad "bash -n $f"
done

echo "== 5. python 语法 =="
for f in dotfiles/quickshell/.config/quickshell/scripts/common/weather.py \
    dotfiles/waybar/.config/waybar/scripts/weather.py; do
    python3 -m py_compile "$REPO_DIR/$f" && ok "py_compile $f" || bad "py_compile $f"
done

echo "== 6. Rust =="
if (cd "$REPO_DIR/src/by-mgr-rs" && cargo check > /tmp/bymgr-cargo-check.out 2>&1); then
    ok "cargo check"
else
    bad "cargo check"; tail -n 20 /tmp/bymgr-cargo-check.out
fi

echo "== 7. QML（字符串级 + 改前快照 diff）=="
QML="$REPO_DIR/dotfiles/quickshell/.config/quickshell/components/RedditControlCenter.qml"
PATHS_QML="$REPO_DIR/dotfiles/quickshell/.config/quickshell/components/Paths.qml"
check_file "$PATHS_QML" "QML 路径单例 Paths.qml"
grep -q 'paletteModeFile' "$PATHS_QML" && ok "Paths.qml 暴露 paletteModeFile" || bad "Paths.qml 缺 paletteModeFile"
grep -q 'selectedVariantFile' "$PATHS_QML" && ok "Paths.qml 暴露 selectedVariantFile" || bad "Paths.qml 缺 selectedVariantFile"
grep -q 'Paths\.paletteModeFile' "$QML" && ok "QML 引用 Paths.paletteModeFile" || bad "QML 未引用 Paths.paletteModeFile"
grep -q 'Paths\.selectedVariantFile' "$QML" && ok "QML 引用 Paths.selectedVariantFile" || bad "QML 未引用 Paths.selectedVariantFile"
if grep -v '^[[:space:]]*//' "$QML" | grep -q '\.config/by-mgr'; then
    bad "QML 非注释行仍有写死路径"
else
    ok "QML 非注释行无写死路径"
fi
BAK="$QML.bak-20261206-bymgr"
if [ -f "$BAK" ]; then
    n=$(diff "$BAK" "$QML" | grep -c '^[<>]')
    [ "$n" = "10" ] && ok "QML 与改前快照只差 10 行（5 改 5）" || bad "QML 与快照差异 $n 行（预期 10）"
else
    echo "SKIP: QML 改前快照缺失（只在改动那台 worktree 里有）"
fi

echo "== 8. 功能测试（只读，BIN=$BIN）=="
if [ ! -x "$BIN" ]; then
    echo "SKIP: 二进制缺失，先 cargo build --release（$BIN）"
else
    for sub in "where" "list" "verify" "trash" "deps"; do
        if "$BIN" $sub > /tmp/bymgr-func.out 2>&1; then ok "by-mgr $sub"; else bad "by-mgr $sub"; head -n 5 /tmp/bymgr-func.out; fi
    done
fi

echo "== 9. 天气配置只读解析（不触发网络）=="
python3 - "$CFG/config/weather.conf" <<'PYEOF'
import sys
loc = {}
with open(sys.argv[1], encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        loc[k.strip()] = v.strip()
print("LOCATION =", loc.get("LOCATION", ""))
sys.exit(0 if loc.get("LOCATION") else 1)
PYEOF
[ $? -eq 0 ] && ok "weather.conf 读到 LOCATION" || bad "weather.conf 未读到 LOCATION"

echo "== 10. 路径变量兜底：除定义处外不得写死 .config/by-mgr =="
# 允许：注释行（# 或 // 开头）、定义文件本身（config.rs、utils.sh、
# theme-sync.sh 文件头的 BY_MGR_DIR=、Paths.qml、weather.py 的 CONF= 行、
# 04_desktop_niri.sh 函数内的局部变量）、app.rs 的菜单说明文字（desc:，只作展示）
if grep -rIn --exclude-dir=__pycache__ --exclude-dir=target --exclude='*.bak-*' \
    --exclude='check-by-mgr-layout.sh' \
    '\.config/by-mgr' "$REPO_DIR/src" "$REPO_DIR/dotfiles" "$REPO_DIR/scripts" \
    | grep -v -E ':[0-9]+:[[:space:]]*(#|//)' \
    | grep -v -E 'src/by-mgr-rs/src/config\.rs:' \
    | grep -v -E 'src/by-mgr-rs/lib/utils\.sh:' \
    | grep -v -E 'theme-sync\.sh:[0-9]+:BY_MGR_DIR=' \
    | grep -v -E 'components/Paths\.qml:' \
    | grep -v -E 'weather\.py:[0-9]+:CONF = ' \
    | grep -v -E '04_desktop_niri\.sh:[0-9]+:[[:space:]]*local by_mgr_state_dir=' \
    | grep -v -E 'ui/app\.rs:[0-9]+:.*desc:' \
    > /tmp/bymgr-path-grep.out; then
    bad "仍有写死路径："; cat /tmp/bymgr-path-grep.out
else
    ok "除定义处外无写死 .config/by-mgr"
fi

echo
echo "结果：PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
