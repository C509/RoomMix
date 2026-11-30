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
- [x] 2 MVP-микшер
- [x] 3 SpatialEngine
- [x] 4 Комната (UI + 3D)
- [x] 5 Акустика
- [x] 6 Head tracking (fallback `CMHeadphoneMotionManager`, «К экрану / К голове», стрелка головы; проверено на слух)
  - Путь с entitlement'ами (head-pose, персональный HRTF) включается через `Local.xcconfig` (см. example) и не проверен: нет Apple ID / профиля.
- [ ] 7 Полировка
  - В режиме Микшер наш выход, похоже, обрабатывается системным Spatial Audio с head tracking, хотя `AVGameBypassSystemSpatialAudio` прочитан (лог при старте). Выяснить другой механизм.
  - Задержка реакции на поворот (Bluetooth 160 мс + конвейер ~17 мс + сэмплы датчиков) заметна - измерить motion-to-sound, сравнить с RoomMix выключенным.
  - Переподключение наушников: движок иногда перестаёт опрашивать source-ноды (overflow растёт, лечится перезапуском). Нужен watchdog: кольцо полное > ~0,5 с -> пересоздать канал.
  - Пересоздавать aggregate + движок не только при смене default device, но и при смене частоты / формата текущего (гипотеза: «странный» звук Safari после переподключения и при включении head tracking на AirPods).
  - При исчезновении устройства aggregate'ы какое-то время ссылаются на мёртвый объект (`no object with given ID`, `server failed to start`) - уничтожать сразу по `kAudioDevicePropertyDeviceIsAlive`.
  - События устройств и перезапуски движка логировать уровнем `notice` (info не сохраняется в `log show`). В zsh вызывать `/usr/bin/log`, `log` - встроенная команда.
  - Задержка YouTube ощутима с RoomMix: браузер компенсирует только задержку своего устройства, наш перехват в расчёт не входит.
  - Сохранять между запусками пресет помещения, «Фон» и препятствие источников.
  - Классификация наушников эвристическая (Bluetooth-колонки = наушники, USB-ЦАП = колонки) - при необходимости «Считать наушниками» в контекстном меню.

## Известные подводные камни
- `AVAudioEnvironmentNode` пространственно обрабатывает только моно-входы: стерео надо даунмиксить или раскладывать на 2 моно-точки.
- Без `AVGameBypassSystemSpatialAudio` системный Spatial Audio может обработать наш выход второй раз.
- Entitlement `com.apple.developer.coremotion.head-pose` может не подписаться личным профилем - тогда fallback на `CMHeadphoneMotionManager`.
- Хелперы браузеров - отдельные процессы: группируй по responsible PID / bundle ID родителя.
- При смене выходного устройства aggregate device надо пересоздать.
- На работающем движке вход в `AVAudioEnvironmentNode` подключать последним: сначала источник -> EQ -> point-mixer, потом point -> Environment. Иначе ветка навсегда перестаёт опрашиваться (тишина + overflow). Покрыто `SpatialEngineRoomTests`.
- `AVAudioEnvironmentNode` с `format: nil` выбирает 44,1 кГц - подключать явным форматом источников.
- У Dynamics Processor нет параметра ratio: сжатие = `Threshold` + `HeadRoom` (3:1 -> headroom = −threshold/3).
- `auAudioUnit` устарел в macOS 27 - использовать `withAUAudioUnit`.
- Restricted entitlements (`com.apple.developer.coremotion.head-pose`, `...spatial-audio.profile-access`) с ad-hoc подписью: `codesign` проходит, но AMFI убивает процесс при запуске (exit 137). Нужен provisioning-профиль; по умолчанию `CODE_SIGN_ENTITLEMENTS` в `Base.xcconfig` - без них.
- Персональный HRTF: в AVFAudio для macOS публичного API нет (PHASE `RenderingMode.client` - только visionOS). Только entitlement.
- `listenerAngularOrientation`: yaw > 0 - поворот слушателя вправо; у CoreMotion yaw > 0 - влево (`HeadPose`, тест `listenerYawSign`).
