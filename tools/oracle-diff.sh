#!/usr/bin/env bash
# L3 外部 oracle 差分（T-W3-6；测试系统设计 §5）。
#
# 静态 oracle（必跑）：`moon run cmd/main -- render` 渲染文本里 apksigner /
#   zipalign 命令行的**每个** flag 必须落在 2026-11-16 抓取的官方 flag 清单内；
#   官方不存在的 `--v31-signing-enabled` 绝不允许出现；V31 配置必须渲染为
#   轮换语义注释 + 官方 `--rotation-min-sdk-version` 且不丢 v3 flag。
# 动态 oracle（可选）：本机存在 apksigner / zipalign 时，用其 `--help` 输出的
#   flag 面与渲染命令逐 flag 差分；工具缺失或不可用 → 显式 SKIPPED，
#   退出码 **78**，不得写成通过。
#
# 退出码：0 = 静态 + 动态 oracle 均通过；1 = 静态或动态差分失败；78 = 动态 oracle SKIPPED。
# 自包含：只读本仓库源码与本机已安装工具，不访问网络。
set -uo pipefail
cd "$(dirname "$0")/.."

MOON="${MOON:-moon}"
command -v "$MOON" >/dev/null 2>&1 || MOON=moon.exe

# 官方 flag 清单（静态 oracle；2026-11-16 抓取官方 apksigner / zipalign 文档。
# 易变事实：官方文档更新须重核本清单）。
APKSIGNER_ALLOW="--min-sdk-version --max-sdk-version --v1-signing-enabled --v2-signing-enabled --v3-signing-enabled --v4-signing-enabled --rotation-min-sdk-version --ks --ks-key-alias --ks-pass --key-pass --out --in --print-certs"
ZIPALIGN_ALLOW="-f -p -v -c -z"
# 官方 apksigner 从未提供该 flag（B21 伪 flag，W3 已删除，静态 oracle 永不容许回归）。
PSEUDO_FLAG="--v31-signing-enabled"

fail=0

render="$("$MOON" run cmd/main -- render 2>/dev/null)"
if [ -z "$render" ]; then
  echo "oracle-diff FAIL: render produced no output" >&2
  exit 1
fi

apk_flags="$(printf '%s\n' "$render" | grep -E '^\$APKSIGNER' | grep -oE '\-\-[a-z0-9-]+' | sort -u)"
zipalign_flags="$(printf '%s\n' "$render" | grep -E '^\$ZIPALIGN' | grep -oE '(^| )-[a-z]+' | sed 's/^ *//' | sort -u)"

if [ -z "$apk_flags" ]; then
  echo "oracle-diff FAIL: no apksigner command line found in rendered script" >&2
  exit 1
fi

for f in $apk_flags; do
  case " $APKSIGNER_ALLOW " in
    *" $f "*) ;;
    *)
      echo "oracle-diff FAIL: apksigner flag $f 不在官方 flag 清单内" >&2
      fail=1
      ;;
  esac
done
for f in $zipalign_flags; do
  case " $ZIPALIGN_ALLOW " in
    *" $f "*) ;;
    *)
      echo "oracle-diff FAIL: zipalign flag $f 不在官方 flag 清单内" >&2
      fail=1
      ;;
  esac
done

if printf '%s\n' "$render" | grep -q -- "$PSEUDO_FLAG"; then
  echo "oracle-diff FAIL: 渲染文本含官方不存在的伪 flag $PSEUDO_FLAG" >&2
  fail=1
fi

# 正方向断言：签名决策确定化所必需的官方 flag 必须在场。
for required in --v3-signing-enabled --min-sdk-version --max-sdk-version; do
  if ! printf '%s\n' "$render" | grep -q -- "$required"; then
    echo "oracle-diff FAIL: apksigner 命令缺官方 flag $required" >&2
    fail=1
  fi
done
for required in -p -f; do
  if ! printf '%s\n' "$zipalign_flags" | grep -qx -- "$required"; then
    echo "oracle-diff FAIL: zipalign 命令缺官方 flag $required" >&2
    fail=1
  fi
done

# V31 静态 oracle：轮换语义注释 + 官方 --rotation-min-sdk-version + 无伪 flag。
v31_render="$("$MOON" run cmd/main -- render --schemes V2,V3,V31 --min-sdk 33 2>/dev/null)"
if [ -z "$v31_render" ]; then
  echo "oracle-diff FAIL: V31 render produced no output" >&2
  fail=1
else
  if ! printf '%s\n' "$v31_render" | grep -q '# V31 rotation:'; then
    echo "oracle-diff FAIL: V31 配置缺轮换语义注释" >&2
    fail=1
  fi
  if ! printf '%s\n' "$v31_render" | grep -q -- '--rotation-min-sdk-version'; then
    echo "oracle-diff FAIL: V31 配置缺官方 --rotation-min-sdk-version" >&2
    fail=1
  fi
  if printf '%s\n' "$v31_render" | grep -q -- "$PSEUDO_FLAG"; then
    echo "oracle-diff FAIL: V31 渲染含伪 flag $PSEUDO_FLAG" >&2
    fail=1
  fi
  if ! printf '%s\n' "$v31_render" | grep -q -- '--v3-signing-enabled true'; then
    echo "oracle-diff FAIL: V31 渲染丢失 v3 flag（V31 必伴 V3）" >&2
    fail=1
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "oracle-diff FAIL: 静态 oracle 差分失败" >&2
  exit 1
fi
echo "oracle-diff: 静态 oracle 通过（apksigner: $(printf '%s\n' "$apk_flags" | grep -c .) flags；zipalign: $(printf '%s\n' "$zipalign_flags" | grep -c .) flags；V31 轮换注释在场；伪 flag 零命中）"

# ---- 动态 oracle（可选）：缺失即显式 SKIPPED（78），不计通过 ----
skipped=0
checked=0

dynamic_check() {
  local tool="$1"
  local flag_list="$2"
  local help_text=""
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "oracle-diff SKIPPED: $tool 未安装（动态 oracle 不可用）"
    skipped=$((skipped + 1))
    return 0
  fi
  if [ "$tool" = "apksigner" ]; then
    help_text="$("$tool" sign --help 2>&1 || true)"
  else
    help_text="$("$tool" --help 2>&1 || true)"
  fi
  if [ -z "$help_text" ]; then
    echo "oracle-diff SKIPPED: $tool --help 不可用（动态 oracle 不可用）"
    skipped=$((skipped + 1))
    return 0
  fi
  local missing=0
  for f in $flag_list; do
    if ! printf '%s\n' "$help_text" | grep -q -- "$f"; then
      echo "oracle-diff FAIL: 本机 $tool 不认识渲染 flag $f" >&2
      missing=1
    fi
  done
  if [ "$missing" -ne 0 ]; then
    return 1
  fi
  checked=$((checked + 1))
  echo "oracle-diff: $tool 动态差分通过（$flag_list）"
}

dynamic_check apksigner "$apk_flags" || { echo "oracle-diff FAIL: apksigner 动态差分失败" >&2; exit 1; }
dynamic_check zipalign "$zipalign_flags" || { echo "oracle-diff FAIL: zipalign 动态差分失败" >&2; exit 1; }

if [ "$checked" -eq 0 ]; then
  echo "oracle-diff SKIPPED: 动态 oracle 全部缺失（exit 78；静态 oracle 已通过，SKIPPED 不计入通过数）"
  exit 78
fi
echo "oracle-diff OK: 静态 oracle 通过；动态 oracle checked=$checked skipped=$skipped"
exit 0
