#!/bin/bash
# Превью иконки приложения (.icon, Icon Composer) без GUI: PNG 1024 и 32, светлая и тёмная тема,
# в build/icon-options. Размеры для Dock / Finder собирает actool при сборке - здесь только проверка правок SVG.
#   Tools/icon.sh                    - RoomMix/AppIcon.icon
#   Tools/icon.sh путь/к/иконке.icon - другие (например, варианты на выбор)
# Рендер - ictool из Icon Composer.app (тот же движок стекла, что у Xcode). `xcrun ictool` - это actool,
# он такого не умеет.
set -euo pipefail
cd "$(dirname "$0")/.."

developer=${DEVELOPER_DIR:-$(xcode-select -p)}
ictool="$(dirname "$developer")/Applications/Icon Composer.app/Contents/Executables/ictool"
[ -x "$ictool" ] || { echo "icon: нет $ictool (нужен Xcode 26+ с Icon Composer)" >&2; exit 1; }

out=build/icon-options
mkdir -p "$out"

if [ $# -gt 0 ]; then
    icons=("$@")
else
    icons=(RoomMix/AppIcon.icon)
fi

for icon in "${icons[@]}"; do
    name=$(basename "$icon" .icon)
    for rendition in Default Dark; do
        theme=$([ "$rendition" = Dark ] && echo dark || echo light)
        for size in 1024 32; do
            file="$out/$name-$theme-$size.png"
            "$ictool" "$icon" --export-image --output-file "$PWD/$file" --platform macOS \
                --rendition "$rendition" --width "$size" --height "$size" --scale 1 >/dev/null
            [ -s "$file" ] || { echo "icon: ictool не создал $file" >&2; exit 1; }
        done
    done
    echo "icon: $name"
done
echo "icon: $PWD/$out"
