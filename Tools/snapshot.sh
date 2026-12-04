#!/bin/bash
# Снимки окна RoomMix для проверки внешнего вида (make snapshots): Debug-сборка в режиме снимков
# (фейковые источники, без звука и без настоящего state.json), каждый сценарий в светлой и тёмной теме.
#
# В build/snapshots: <сценарий>-<тема>.png - screencapture -l (со стеклом и материалами). Нужно разрешение
# «Запись экрана» для приложения, из которого запущен скрипт (после выдачи - перезапустить это приложение).
# Запуск через `open`: LaunchServices делает приложение активным - окно снимается в активном виде.
#
# SCENARIOS="room empty" THEMES=dark Tools/snapshot.sh - выборочно.
set -u
cd "$(dirname "$0")/.."

APP=build/Build/Products/Debug/RoomMix.app
OUT="$PWD/build/snapshots"
SCENARIOS=${SCENARIOS:-"room empty noHeadphones iconAndText minimum popover mixerSource"}
THEMES=${THEMES:-"light dark"}

[ -d "$APP" ] || { echo "snapshot: нет $APP - сначала make build" >&2; exit 1; }
mkdir -p "$OUT"
captured=0
failed=0

for theme in $THEMES; do
    for scenario in $SCENARIOS; do
        rm -f "$OUT/window-id"
        open -n "$APP" --args -snapshot "$scenario" -appearance "$theme" -snapshotDir "$OUT"
        for _ in $(seq 100); do
            [ -s "$OUT/window-id" ] && break
            sleep 0.1
        done
        if [ -s "$OUT/window-id" ]; then
            if screencapture -x -o -l "$(cat "$OUT/window-id")" "$OUT/$scenario-$theme.png" 2>/dev/null; then
                captured=$((captured + 1))
            else
                failed=$((failed + 1))
            fi
            echo "snapshot: $scenario-$theme"
        else
            echo "snapshot: $scenario-$theme - окно не появилось" >&2
        fi
        pkill -f -- "-snapshotDir $OUT" 2>/dev/null
        for _ in $(seq 50); do pgrep -f -- "-snapshotDir $OUT" >/dev/null || break; sleep 0.1; done
    done
done
rm -f "$OUT/window-id"

if [ "$failed" -gt 0 ]; then
    echo "snapshot: screencapture не смог снять $failed окон - нет разрешения «Запись экрана»" >&2
    echo "          (Системные настройки > Конфиденциальность > Запись экрана, потом перезапуск)" >&2
    exit 1
fi
echo "snapshot: $OUT"
