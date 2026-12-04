#!/bin/bash
# Автоматическая проверка правил CLAUDE.md, которые ловятся текстовым поиском.
# Остальное (смысл realtime-кода, ramp, уничтожение tap'ов) - ревью; @_noLocks проверяет компилятор.
set -u
cd "$(dirname "$0")/.."

failures=0
fail() {
    echo "lint: $1" >&2
    echo "$2" | sed 's/^/    /' >&2
    failures=$((failures + 1))
}

sources=(RoomMix Tools/tonegen)

# 1. Core Audio C API - только через AudioObject+Helpers.swift.
out=$(grep -rnE '\b(AudioObject(Get|Set|Add|Remove|Has)[A-Za-z]*|AudioDevice(Create|Destroy|Start|Stop)[A-Za-z]*|AudioHardware(Create|Destroy)[A-Za-z]*)\(' RoomMix --include='*.swift' \
    | grep -v 'RoomMix/Audio/CoreAudio/AudioObject+Helpers.swift')
[ -n "$out" ] && fail "Core Audio вызывается в обход AudioObject+Helpers.swift" "$out"

# 2. Ошибка Core Audio не теряется молча: вместо try? - attempt(...) с логом.
out=$(grep -rnE 'try\? *[A-Za-z_.()]*\b(read|readArray|readString|readObject|write|writeObject|isAlive|deviceUID|nominalSampleRate|bufferFrameSize|transportType|outputDataSource|currentOutput|defaultOutputDevice|addListener|devices|taps)\(' RoomMix --include='*.swift')
[ -n "$out" ] && fail "try? на вызове Core Audio - используйте attempt(_:log:_:)" "$out"
out=$(grep -rnE 'try\? *AudioHardware\.' RoomMix --include='*.swift')
[ -n "$out" ] && fail "try? на создании/уничтожении tap'а или aggregate'а" "$out"

# 3. print в приложении запрещён (realtime и вообще - только Logger).
out=$(grep -rnE '(^|[^A-Za-z_.])print\(' RoomMix --include='*.swift')
[ -n "$out" ] && fail "print в приложении - используйте Logger" "$out"

# 4. Каждая функция в секции "MARK: - REALTIME" помечена @_noLocks (тогда компилятор запретит аллокации и локи).
for file in $(grep -rlE 'MARK: - REALTIME' "${sources[@]}" --include='*.swift'); do
    out=$(awk '
        /MARK: - REALTIME/ { rt = 1; next }
        /MARK: -/ { rt = 0 }
        rt && /^[[:space:]]*(@[A-Za-z_]+[[:space:]]*)*(static |mutating |private |fileprivate )*func / {
            if (prev !~ /@_noLocks/ && $0 !~ /@_noLocks/) print FILENAME ":" NR ": " $0
        }
        { if ($0 !~ /^[[:space:]]*\/\//) prev = $0 }
    ' "$file")
    [ -n "$out" ] && fail "функция в REALTIME-секции без @_noLocks" "$out"
done

# 5. В realtime-секциях - ни логов, ни async, ни очередей, ни коллекций.
for file in $(grep -rlE 'MARK: - REALTIME' "${sources[@]}" --include='*.swift'); do
    out=$(awk '
        /MARK: - REALTIME/ { rt = 1; next }
        /MARK: -/ { rt = 0 }
        rt && /(Logger|\.log\(|print\(|await |DispatchQueue|NSLock|Mutex|\[[A-Za-z]+\]\(|Array\(|Dictionary\(|String\()/ { print FILENAME ":" NR ": " $0 }
    ' "$file")
    [ -n "$out" ] && fail "запрещённое в REALTIME-секции" "$out"
done

# 6. Акустические формулы (дБ, степени) - только в AcousticsModel. LevelMeter - индикатор, не акустика.
out=$(grep -rnE '\b(log10|pow)\(' RoomMix --include='*.swift' \
    | grep -vE 'RoomMix/Audio/Acoustics/AcousticsModel.swift|RoomMix/State/LevelMeter.swift')
[ -n "$out" ] && fail "формула вне AcousticsModel" "$out"

# 7. .xcodeproj генерируется - в git его быть не должно.
out=$(git ls-files | grep -E '\.(xcodeproj|pbxproj)(/|$)')
[ -n "$out" ] && fail ".xcodeproj в git - только project.yml + make gen" "$out"

# 8. Каждый create tap/aggregate имеет парный destroy в том же файле.
for pair in 'createProcessTap:destroyProcessTap' 'createAggregateDevice:destroyAggregateDevice'; do
    create=${pair%%:*}; destroy=${pair##*:}
    for file in $(grep -rlE "AudioHardware\.$create\(" RoomMix --include='*.swift'); do
        grep -qE "AudioHardware\.$destroy\(" "$file" || fail "$create без $destroy" "$file"
    done
done

# 10. Отступы UI - только по шкале (`UI/Metrics.swift`): в padding / spacing / offset нет числовых литералов, кроме 0.
#     Исключение - строка с пометкой `// lint: geometry` и причиной.
out=$(grep -rnE '(\.padding\(|spacing: *|\.offset\()' RoomMix/UI --include='*.swift' \
    | grep -v 'lint: geometry' \
    | grep -E '(\.padding\(|spacing: *|\.offset\()[^)]*[^A-Za-z_.0-9][1-9]')
[ -n "$out" ] && fail "число в отступе UI - Spacing.* / Metrics.* (UI/Metrics.swift)" "$out"

# 9. Режим снимков окна (фейковые источники, `make snapshots`) - только в Debug: всё, что его касается, внутри #if DEBUG.
out=$(find RoomMix -name '*.swift' -print0 | xargs -0 awk '
    FNR == 1 { depth = 0; delete debug }
    /^[[:space:]]*#if/ { depth++; debug[depth] = ($0 ~ /#if[[:space:]]+DEBUG[[:space:]]*$/); next }
    /^[[:space:]]*#else/ { debug[depth] = 0; next }
    /^[[:space:]]*#endif/ { depth--; next }
    /^[[:space:]]*\/\// { next }
    /((^|[^A-Za-z_])Snapshot|ForSnapshot|isSnapshot|snapshotWindow|-snapshot)/ {
        inside = 0
        for (i = 1; i <= depth; i++) if (debug[i]) inside = 1
        if (!inside) print FILENAME ":" FNR ": " $0
    }
')
[ -n "$out" ] && fail "режим снимков вне #if DEBUG" "$out"

if [ "$failures" -gt 0 ]; then
    echo "lint: нарушений: $failures" >&2
    exit 1
fi
echo "lint: ok"
