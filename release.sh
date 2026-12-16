#!/bin/bash
# Выпуск новой версии RequiemNotch для автообновлений (Sparkle + GitHub Releases).
# Использование (из любой папки):
#   ./release.sh --build "Что нового в этой версии"
#   ./release.sh ~/Desktop/RequiemNotch.app "Что нового в этой версии"
#   ./release.sh --dry-run --build "Проверка сборки и подписи без публикации"
set -euo pipefail

REPO="requiemqqe/RequiemNotch"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

USE_XCODEBUILD=0
DRY_RUN=0
POSITIONAL=()

for arg in "$@"; do
  case "$arg" in
    --build|-b)
      USE_XCODEBUILD=1
      ;;
    --dry-run|-n)
      DRY_RUN=1
      ;;
    --help|-h)
      echo "Использование:"
      echo "  ./release.sh --build \"Описание изменений\""
      echo "  ./release.sh /path/to/RequiemNotch.app \"Описание изменений\""
      echo "Флаги:"
      echo "  --build, -b    Собрать Release-сборку через xcodebuild автоматически"
      echo "  --dry-run, -n  Собрать, упаковать и подписать без изменения appcast.xml и публикации"
      exit 0
      ;;
    *)
      POSITIONAL+=("$arg")
      ;;
  esac
done

if [ "$USE_XCODEBUILD" -eq 1 ]; then
  NOTES="${POSITIONAL[0]:-Bug fixes and improvements.}"
  BUILD_DIR="$SCRIPT_DIR/build/xcodebuild"
  echo "→ Собираю Release-версию через xcodebuild…"
  xcodebuild \
    -project "$SCRIPT_DIR/RequiemNotch.xcodeproj" \
    -scheme RequiemNotch \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    build
  APP="$BUILD_DIR/Build/Products/Release/RequiemNotch.app"
else
  APP="${POSITIONAL[0]:?Укажи --build или путь к RequiemNotch.app, например: ./release.sh --build \"Что нового\"}"
  NOTES="${POSITIONAL[1]:-Bug fixes and improvements.}"
fi

[ -d "$APP" ] || { echo "Не найдено приложение: $APP"; exit 1; }
[ -f appcast.xml ] || { echo "Не найден appcast.xml в $SCRIPT_DIR"; exit 1; }

PLIST="$APP/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$PLIST")
MIN_OS=$(/usr/libexec/PlistBuddy -c "Print LSMinimumSystemVersion" "$PLIST" 2>/dev/null || echo "14.0")

# Номер сборки должен расти с каждым выпуском, иначе Sparkle не увидит обновление
if [ "$DRY_RUN" -eq 0 ] && grep -q "<sparkle:version>$BUILD</sparkle:version>" appcast.xml; then
  echo "Сборка $BUILD уже выпущена. Увеличь Build в Xcode (General → Identity) и собери заново."
  exit 1
fi

# Утилита подписи из пакета Sparkle (ищем сначала в локальной сборке, затем в DerivedData Xcode)
SIGN_UPDATE=$(find "$SCRIPT_DIR/build" "$HOME/Library/Developer/Xcode/DerivedData" \
  -path "*artifacts/sparkle/Sparkle/bin/sign_update" -type f 2>/dev/null | head -1 || true)
[ -n "$SIGN_UPDATE" ] || { echo "Не найден sign_update. Собери проект хотя бы раз (через Xcode или --build)."; exit 1; }

mkdir -p releases
ZIP="releases/RequiemNotch-$VERSION.zip"
rm -f "$ZIP"
echo "→ Упаковываю $VERSION ($BUILD)…"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "→ Подписываю обновление…"
SIGNATURE=$("$SIGN_UPDATE" "$ZIP")

URL="https://github.com/$REPO/releases/download/v$VERSION/RequiemNotch-$VERSION.zip"
ITEM=$(mktemp)
cat > "$ITEM" <<ITEM_EOF
    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -R)</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <description><![CDATA[<p>$NOTES</p>]]></description>
      <enclosure url="$URL" $SIGNATURE type="application/octet-stream"/>
    </item>
ITEM_EOF

# Текст страницы релиза: что нового + короткая инструкция по установке
RELEASE_NOTES="releases/notes-$VERSION.md"
cat > "$RELEASE_NOTES" <<NOTES_EOF
$NOTES

### Installation / Установка

1. Download **RequiemNotch-$VERSION.zip** below, open it and drag **RequiemNotch** into **Applications**.
   Скачайте **RequiemNotch-$VERSION.zip** ниже, откройте и перетащите **RequiemNotch** в **Программы**.
2. Unblock the first launch once — run in Terminal:
   Разблокируйте первый запуск один раз — выполните в Терминале:
   \`\`\`
   xattr -dr com.apple.quarantine /Applications/RequiemNotch.app
   \`\`\`
3. Launch RequiemNotch and hover over the notch. / Запустите RequiemNotch и наведите курсор на вырез.

Already installed? The app will offer this update by itself.
Уже установлено? Приложение само предложит это обновление.

Requires macOS 14 or later. More in the [README](https://github.com/$REPO#readme).
NOTES_EOF

if [ "$DRY_RUN" -eq 1 ]; then
  echo "→ [dry-run] Архив: $ZIP"
  echo "→ [dry-run] Заметки: $RELEASE_NOTES"
  echo "→ [dry-run] Запись для appcast.xml:"
  cat "$ITEM"
  rm -f "$ITEM"
  exit 0
fi

# Новая версия встаёт первой в списке
sed -i '' "/<!-- releases -->/r $ITEM" appcast.xml
rm -f "$ITEM"
echo "→ appcast.xml обновлён"

if command -v gh >/dev/null 2>&1; then
  echo "→ Создаю релиз на GitHub…"
  gh release create "v$VERSION" "$ZIP" --repo "$REPO" --title "RequiemNotch $VERSION" --notes-file "$RELEASE_NOTES"
  git add appcast.xml
  if ! git diff --quiet -- RequiemNotch.xcodeproj/project.xcproj; then
    echo "ℹ Обнаружены изменения версии в RequiemNotch.xcodeproj/project.xcproj — добавляю в коммит."
    git add RequiemNotch.xcodeproj/project.xcproj
  fi
  git commit -m "Release $VERSION"
  git push
  echo "✓ Готово: у пользователей появится обновление до $VERSION"
else
  echo ""
  echo "Осталось два шага вручную:"
  echo "1. github.com/$REPO → Releases → Draft a new release"
  echo "   Tag: v$VERSION, приложи файл $ZIP,"
  echo "   в описание вставь текст из $RELEASE_NOTES → Publish release"
  echo "2. git add appcast.xml && git commit -m \"Release $VERSION\" && git push"
fi
