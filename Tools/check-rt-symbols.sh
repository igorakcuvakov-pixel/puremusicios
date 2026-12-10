#!/bin/bash
# Скан символов RT-единиц (§7.1 спеки, план 10b): в аудиопотоке нет аллокаций, блокировок, dispatch и Objective-C.
# RealtimeSanitizer в Xcode 27.2 нет (S10.7), поэтому проверка — по неопределённым символам объектных файлов.
# CEQ: eq_rt, eq_dyn, eq_auto, eq_design, eq_meter, eq_ab, eq_tap. CPlayer (узел движка сохранённых треков): pl_render,
# измеритель уровней pl_meter (план 11) и рендер-блок PLRenderUnit.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-$ROOT/Packages/Equalizer/Sources/CEQ}"
PLAYER="${2:-$ROOT/Packages/Player/Sources/CPlayer}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
FORBIDDEN='^_(malloc|calloc|realloc|free|pthread_mutex_[a-z_]+|os_unfair_lock_[a-z_]+|dispatch_[a-z_]+|objc_[A-Za-z_]+|swift_[A-Za-z_]+|_Block_copy|_Block_release|printf|fprintf|puts)$'
# Не-RT функции самого ядра (аллокации и мьютекс внутри): из RT-единиц их звать нельзя.
CORE='^_(eq_filter_new|eq_filter_free|eq_stream_(create|destroy|prepare|prepare_format|unprepare)|eq_engine_create|eq_ab_create|eq_ab_destroy|eq_line_create|eq_line_destroy|shared_filter)$'
status=0
check() {   # $1 — каталог, $2 — единица, $3 — шаблон запрещённых
  [ -f "$1/$2.c" ] || return 0
  xcrun clang -c -O2 -std=gnu11 -fblocks -I "$1/include" "$1/$2.c" -o "$OUT/$2.o"
  bad=$(nm -u "$OUT/$2.o" | grep -E "$3" || true)
  if [ -n "$bad" ]; then
    echo "RT FAIL $2.c: $(echo "$bad" | tr '\n' ' ')"
    status=1
  else
    echo "RT OK $2.c"
  fi
}
# eq_tap.c: колбэки tap — process RT, а init/prepare/finalize зовут жизнь потока (не RT), поэтому для неё — только FORBIDDEN.
for unit in eq_rt eq_dyn eq_auto eq_design eq_meter eq_ab eq_line eq_tap; do
  pattern="$FORBIDDEN"
  [ "$unit" = eq_tap ] || pattern="$FORBIDDEN|$CORE"
  check "$SRC" "$unit" "$pattern"
done
check "$PLAYER" pl_render "$FORBIDDEN|$CORE"
check "$PLAYER" pl_meter "$FORBIDDEN|$CORE|^_pl_meter_(create|destroy)$"
# Рендер-блок PLRenderUnit (ARC): один хвостовой переход в pl_render — ни вызовов, ни objc_retain/release.
if [ -f "$PLAYER/PLRenderUnit.m" ]; then
  xcrun clang -c -O2 -fobjc-arc -fblocks -I "$PLAYER/include" "$PLAYER/PLRenderUnit.m" -o "$OUT/PLRenderUnit.o"
  body=$(xcrun objdump -d --no-show-raw-insn "$OUT/PLRenderUnit.o" |
         awk '/internalRenderBlock\]_block_invoke>:/{p=1; next} p && /^$/{exit} p{print}')
  if [ -z "$body" ] || echo "$body" | grep -qE $'\tbl(r)?\t'; then
    echo "RT FAIL PLRenderUnit render block: $(echo "$body" | grep -E $'\tbl' | tr '\n' ' ')"
    status=1
  else
    echo "RT OK PLRenderUnit render block"
  fi
fi
exit $status
