#!/usr/bin/env bash
# 变异自检门禁（T-W9-2；测试系统设计 §8.4）。
# 两组成员缺陷注入：每个缺陷必须让测试套件变红，还原后必须复绿。
#
# A 组（§8.4 规定的核心不变量，A1/A2/A3/A5 断言）：
#   A1 跳过 validate_native_manifest 的哈希登记检查（A2 fail-closed 回归）
#   A2 放行 looks_like_key_material 恒 false（A3 边界纯净 / 密钥引用制回归）
#   A3 篡改 step_rank 使 Zipalign > Apksigner（A1/A5 全序契约回归）
# B 组（工作包缺陷回归）：
#   B1 移除渲染头 set -eu（W2 fail-closed）
#   B2 V31 轮换标记失效（W3 签名保真）
#   B3 jdk_major 位数上限失效（W6 溢出防护）
#
# 自包含：备份用 mktemp，trap 保证任何退出路径都还原源码。
set -euo pipefail
cd "$(dirname "$0")/.."

# WSL interop 兼容：无 moon 时回退 moon.exe。
MOON="${MOON:-moon}"
command -v "$MOON" >/dev/null 2>&1 || MOON=moon.exe

tmp="$(mktemp -d)"
cp moon_android.mbt "$tmp/moon_android.mbt.bak"
cp jdk.mbt "$tmp/jdk.mbt.bak"
cp native_abi.mbt "$tmp/native_abi.mbt.bak"
restore_files() {
  cp "$tmp/moon_android.mbt.bak" moon_android.mbt
  cp "$tmp/jdk.mbt.bak" jdk.mbt
  cp "$tmp/native_abi.mbt.bak" native_abi.mbt
}
cleanup() {
  restore_files
  rm -rf "$tmp"
}
trap cleanup EXIT

detected=0

expect_red() {
  local label="$1"
  if "$MOON" test >"$tmp/mutation.log" 2>&1; then
    echo "mutation-selfcheck FAIL: $label survived (tests stayed green)" >&2
    exit 1
  fi
  echo "mutation-selfcheck OK: $label turned tests red"
  detected=$((detected + 1))
  restore_files
}

# A1：validate_native_manifest 的「未登记哈希」分支改为放行。
sed -i 's|None => raise InvalidNativeLib("SHA-256 未登记：" + lib.dir)|None => ()|' native_abi.mbt
expect_red "A1 skip manifest hash check"

# A2：密钥材料启发式恒返回 false（四入口密钥引用制被放行）。
sed -i 's|let lower = ref_.to_lower()|let lower = ""|' moon_android.mbt
expect_red "A2 disable key-material guard"

# A3：步骤秩倒置（Zipalign 秩 6 → 8，排在 Apksigner(7) 之后）。
sed -i 's|    Zipalign => 6|    Zipalign => 8|' moon_android.mbt
expect_red "A3 invert step rank Zipalign>Apksigner"

# B1：set -eu 头消失。
sed -i 's|#!/bin/sh\\nset -eu\\n|#!/bin/sh\\n|' moon_android.mbt
expect_red "B1 remove set -eu"

# B2：V31 轮换标记失效。
sed -i 's|has_v31 = true|has_v31 = false|' moon_android.mbt
expect_red "B2 disable V31 rotation marker"

# B3：位数上限失效。
sed -i 's|if first_digits > 9 {|if false {|' jdk.mbt
expect_red "B3 disable digit cap"

# 还原后必须复绿。
if ! "$MOON" test >"$tmp/final.log" 2>&1; then
  echo "mutation-selfcheck FAIL: suite not green after restore" >&2
  cat "$tmp/final.log" >&2
  exit 1
fi
grep -E '^Total tests:' "$tmp/final.log"
echo "mutation-selfcheck OK: $detected/$detected defects detected (A 组 3 + B 组 3), suite green after restore"
