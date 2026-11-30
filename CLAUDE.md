# CLAUDE.md - RoomMix

Menu bar-приложение для macOS 27: громкость по приложениям + "виртуальная комната" с пространственным звуком в наушниках.
Полная спецификация: `SPEC.md`. Читай её перед каждым этапом.

## Стек
- Swift 6 (strict concurrency), SwiftUI, `MenuBarExtra(.window)`, `@Observable`.
- Core Audio Process Taps (`AudioHardwareCreateProcessTap`, `CATapDescription`), приватный aggregate device.
- AVAudioEngine + `AVAudioEnvironmentNode` (HRTF), CoreMotion как fallback для head tracking.
- Deployment target: macOS 27.0. Без sandbox. Без сторонних зависимостей (кроме XcodeGen для генерации проекта).

## Команды
- `make gen` - `xcodegen generate`
- `make build` - `xcodebuild -scheme RoomMix -configuration Debug build`
- `make test` - юнит-тесты
- `make run` - сборка и запуск .app
- Перед завершением любой задачи: `make build && make test` без ошибок и предупреждений.

## Правила
- Не редактируй `.xcodeproj` / `.pbxproj` руками - только `project.yml` + `make gen`.
- Realtime-код (IOProc, `AVAudioSourceNode` render block): никаких аллокаций, локов, `print`, Swift-коллекций с рефкаунтингом, `async`. Только заранее выделенные буферы и атомики.
- Все обращения к Core Audio - через типизированные хелперы в `Audio/CoreAudio/AudioObject+Helpers.swift`, каждый `OSStatus` проверяется и превращается в `throw`.
- Каждый созданный tap и aggregate device обязательно уничтожается (`AudioHardwareDestroyProcessTap`, `AudioHardwareDestroyAggregateDevice`) при выходе, смене устройства и исчезновении процесса.
- Свой процесс всегда исключён из tap'ов.
- Изменения громкости и позиций сглаживаются (ramp 10-20 мс), чтобы не было щелчков.
- Акустические формулы живут только в `AcousticsModel` как чистые функции и покрыты тестами.
- UI: минимализм. Системные материалы, SF Symbols, никаких лишних экранов. Новая настройка в UI - только если без неё нельзя.
- Не выдумывай API. Если не уверен в сигнатуре Core Audio / AVFAudio для macOS 27 - проверь заголовки SDK (`xcrun --show-sdk-path`) и скажи, что проверил.
- Я не могу проверить звук за тебя автоматически: в конце этапа со звуком дай короткий чеклист прослушивания (5-7 пунктов).

## Рабочий процесс
1. Каждый этап из `SPEC.md` §5 начинай в plan mode: план файлов + риски, жди моего "ок".
2. Реализуй, собери, прогони тесты.
3. Дай чеклист ручной проверки, дождись ответа.
4. Коммит: `stage N: <что сделано>`.
5. Обнови раздел "Статус" ниже.

## Статус
- [x] 0 Каркас
- [x] 1 ProcessMonitor
- [ ] 2 MVP-микшер
- [ ] 3 SpatialEngine
- [ ] 4 Комната (UI + 3D)
- [ ] 5 Акустика
- [ ] 6 Head tracking
- [ ] 7 Полировка

## Известные подводные камни
- `AVAudioEnvironmentNode` пространственно обрабатывает только моно-входы: стерео надо даунмиксить или раскладывать на 2 моно-точки.
- Без `AVGameBypassSystemSpatialAudio` системный Spatial Audio может обработать наш выход второй раз.
- Entitlement `com.apple.developer.coremotion.head-pose` может не подписаться личным профилем - тогда fallback на `CMHeadphoneMotionManager`.
- Хелперы браузеров - отдельные процессы: группируй по responsible PID / bundle ID родителя.
- При смене выходного устройства aggregate device надо пересоздать.
