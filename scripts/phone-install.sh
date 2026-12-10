#!/bin/bash
# Сборка Release из zachem и установка ПОВЕРХ приложения на телефон.
# Каждый раз перевыпускает профиль подписи (бесплатная команда — 7 дней с момента установки).
# Никогда не удаляет приложение с телефона: библиотека должна пережить установку.
# Использование: scripts/phone-install.sh <номер сборки>   (project.yml на zachem уже поднят до него)
set -euo pipefail

N="${1:?номер сборки}"
S="${PLASTINKA_SCRATCH:-${TMPDIR%/}/plastinka-build}"
WT="$S/wt-verify"
DD="$S/dd-app"
UDID="${PLASTINKA_UDID:?set PLASTINKA_UDID to your iPhone UDID (see xcrun devicectl list devices)}"
BID="${PLASTINKA_BUNDLE_ID:?set PLASTINKA_BUNDLE_ID to match Config/Signing.local.xcconfig}"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"

# 1. Профиль: убрать закэшированные профили Н.Музыки (только её), чтобы Xcode выпустил новые.
#    Убранные лежат в своей папке этого запуска — если Xcode не сможет выпустить новые, они вернутся на место.
RUNP="$S/old-profiles/run-$N-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUNP"
moved=0
for f in "$PROFILES"/*.mobileprovision; do
  [ -e "$f" ] || continue
  if security cms -D -i "$f" 2>/dev/null | grep -q "$BID"; then mv "$f" "$RUNP/"; moved=$((moved + 1)); fi
done
echo "старых профилей убрано: $moved"
restore_profiles() { for f in "$RUNP"/*.mobileprovision; do [ -e "$f" ] && mv "$f" "$PROFILES/"; done; return 0; }

# 2. Сборка. Временную папку может стереть перезагрузка — рабочее дерево пересоздаётся само.
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$S/gitenv.sh" ] && source "$S/gitenv.sh"   # обход зависания на подмодуле SQLiteLib (только для этого процесса)
if [ ! -d "$WT/.git" ] && [ ! -f "$WT/.git" ]; then
  git -C "$REPO" worktree prune
  git -C "$REPO" worktree add -q --detach "$WT" zachem
fi
cp "$REPO/Config/Signing.local.xcconfig" "$WT/Config/Signing.local.xcconfig"
for m in "$REPO"/Packages/*/.swiftpm/configuration/mirrors.json; do
  rel="${m#"$REPO"/}"; mkdir -p "$WT/$(dirname "$rel")"; cp "$m" "$WT/$rel"
done
cd "$WT"
git checkout -q --detach zachem
grep -q "CURRENT_PROJECT_VERSION: \"$N\"" project.yml || { echo "project.yml на zachem не на сборке $N"; exit 1; }
xcodegen generate -q
mkdir -p Plastinka.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration
cp "$S/xcode-mirrors.json" Plastinka.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration/mirrors.json
build() {
  xcodebuild -project Plastinka.xcodeproj -scheme Plastinka -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$DD" "$@" build > "$S/build-$N.log" 2>&1
}
if ! build -allowProvisioningUpdates; then
  if grep -q "No Accounts" "$S/build-$N.log"; then
    # В Xcode нет Apple ID — новый профиль не выпустить. Возвращаем прежние и собираем с ними;
    # шаг 3 ниже всё равно не пустит профиль, которому осталось меньше 6 суток.
    restore_profiles
    echo "ВНИМАНИЕ: в Xcode нет Apple ID (Xcode → Settings → Accounts) — профиль НЕ перевыпущен, собираю с прежним"
    build || { restore_profiles; tail -30 "$S/build-$N.log"; exit 1; }
  else
    restore_profiles; tail -30 "$S/build-$N.log"; exit 1
  fi
fi
APP="$DD/Build/Products/Release-iphoneos/Plastinka.app"
codesign --verify --deep --strict "$APP"
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Info.plist")" = "$N" ] || { echo "в сборке не тот номер"; exit 1; }

# 3. Профили в сборке должны быть свежими: срок не меньше 6 суток вперёд (приложение и расширение).
need=$(( $(date +%s) + 6 * 86400 ))
for p in "$APP/embedded.mobileprovision" "$APP"/PlugIns/*.appex/embedded.mobileprovision; do
  [ -e "$p" ] || continue
  exp=$(security cms -D -i "$p" | plutil -extract ExpirationDate raw -o - -)
  ts=$(TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%SZ" "$exp" +%s)
  echo "профиль $(basename "$(dirname "$p")"): до $exp"
  [ "$ts" -ge "$need" ] || { echo "профиль не перевыпущен"; exit 1; }
done

# 4. Копии сборки: .app и .ipa (для SideStore); прежние промежуточные — удалить.
mkdir -p "$S/ready"
rm -rf "$S"/ready/Plastinka-*.app "$S"/ready/Plastinka-*.ipa
ditto "$APP" "$S/ready/Plastinka-$N.app"
T=$(mktemp -d "$S/ipa.XXXX"); mkdir "$T/Payload"; ditto "$APP" "$T/Payload/Plastinka.app"
(cd "$T" && zip -qry "$S/ready/Plastinka-$N.ipa" Payload); rm -rf "$T"

# 5. Телефон: ждать, сверить библиотеку до и после, поставить поверх, запустить.
until xcrun devicectl list devices 2>/dev/null | grep "$UDID" | grep -q "available (paired)"; do sleep 20; done
list() {
  local out i
  for i in 1 2 3 4 5 6 7 8; do
    if out=$(xcrun devicectl device info files --device "$UDID" --domain-type appDataContainer \
        --domain-identifier "$BID" --subdirectory Documents 2>&1) && ! grep -q ERROR <<<"$out"; then
      grep -o '[^ /]*\.caf' <<<"$out" | sort -u; return 0
    fi
    sleep 15
  done
  return 1
}
list > "$S/before-$N.txt" || { echo "не прочитать файлы с телефона — он заблокирован?"; exit 1; }
xcrun devicectl device install app --device "$UDID" "$S/ready/Plastinka-$N.app" > "$S/install-$N.log" 2>&1 \
  || { cat "$S/install-$N.log"; exit 1; }
for i in 1 2 3 4 5 6; do
  xcrun devicectl device process launch --device "$UDID" "$BID" 2>&1 | grep -q "Launched" && { echo "запущено"; break; }
  sleep 10
done
sleep 5
list > "$S/after-$N.txt" || { echo "после установки не прочитать файлы"; exit 1; }
echo "треков до: $(wc -l < "$S/before-$N.txt" | tr -d ' ')  после: $(wc -l < "$S/after-$N.txt" | tr -d ' ')  пропало: $(comm -23 "$S/before-$N.txt" "$S/after-$N.txt" | wc -l | tr -d ' ')"
