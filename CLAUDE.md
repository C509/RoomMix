# CLAUDE.md - RoomMix

Menu bar-приложение для macOS 27: громкость по приложениям + "виртуальная комната" с пространственным звуком в наушниках.
Полная спецификация: `SPEC.md`. Читай её перед каждым этапом.

## Стек
- Swift 6 (strict concurrency), SwiftUI, `@Observable`. Строка меню - свой `NSStatusItem` + `NSPopover` с SwiftUI-содержимым (у `MenuBarExtra` нет API открыть поповер программно, а он нужен хоткею ⌃⌥M); окно комнаты - `NSWindow` + `NSHostingView`.
- Core Audio Process Taps (`AudioHardwareCreateProcessTap`, `CATapDescription`), приватный aggregate device.
- AVAudioEngine + `AVAudioEnvironmentNode` (HRTF), CoreMotion как fallback для head tracking.
- Deployment target: macOS 27.0. Без sandbox. Без сторонних зависимостей (кроме XcodeGen для генерации проекта).

## Команды
- `make gen` - `xcodegen generate`
- `make build` - `xcodebuild -scheme RoomMix -configuration Debug build`
- `make test` - юнит-тесты
- `make lint` - автоматическая проверка правил ниже (`Tools/lint.sh`)
- `make run` - сборка и запуск .app
- `make install` - Release-копия в /Applications (для ежедневного использования и автозапуска)
- `make tonegen ARGS="clicks 20"` - тестовый сигнал (`tone <Гц>`, `pink`, `clicks`) для проверки позиций
- `make icon` - превью иконки `RoomMix/AppIcon.icon` (PNG 1024 и 32, светлая и тёмная) в `build/icon-options`; `Tools/icon.sh путь.icon` - другие
- `python3 Tools/menubar-icon.py > RoomMix/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.svg` - иконка строки меню (параметры - в начале скрипта)
- `make snapshots` - снимки окна и поповера без звука (фейковые источники, светлая и тёмная тема) в `build/snapshots`; `SCENARIOS="room empty" THEMES=dark Tools/snapshot.sh` - выборочно. Нужно разрешение «Запись экрана» для приложения, из которого запускается
- Перед завершением любой задачи: `make build && make test && make lint` без ошибок и предупреждений (кроме сообщения Xcode `appintentsmetadataprocessor ... skipped` - его не отключить).

## Правила
- Не редактируй `.xcodeproj` / `.pbxproj` руками - только `project.yml` + `make gen`.
- Realtime-код (IOProc, `AVAudioSourceNode` render block): никаких аллокаций, локов, `print`, Swift-коллекций с рефкаунтингом, `async`. Только заранее выделенные буферы и атомики.
- Все обращения к Core Audio - через типизированные хелперы в `Audio/CoreAudio/AudioObject+Helpers.swift`, каждый `OSStatus` проверяется и превращается в `throw`. Не `try?`, а `attempt(_:log:_:)`: ошибка попадает в лог.
- Каждый созданный tap и aggregate device обязательно уничтожается (`AudioHardwareDestroyProcessTap`, `AudioHardwareDestroyAggregateDevice`) при выходе, смене устройства и исчезновении процесса.
- Свой процесс всегда исключён из tap'ов.
- Изменения громкости и позиций сглаживаются (ramp 10-20 мс), чтобы не было щелчков. То, что движок применяет скачком (ветка, reverb, ориентация слушателя), - под провалом gain (`MixerChannel.beginDip`, `AppAudioStore.dipRoom`).
- Акустические формулы живут только в `AcousticsModel` как чистые функции и покрыты тестами.
- UI: минимализм. Системные материалы, SF Symbols, никаких лишних экранов. Новая настройка в UI - только если без неё нельзя.
- Отступы - только `Spacing` (4 / 8 / 12 / 16), размеры контролов - только `Metrics` (`UI/Metrics.swift`); числа в `padding` / `spacing` / `offset` ловит `make lint` (правило 10).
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
- [x] 7 Полировка (проверено на слух 02.12: все 7 пунктов чеклиста)
  - Сохранение по bundle ID (громкость, mute, режим, позиция, «Фон», препятствие, помещение, привязка) и сцены; горячая смена устройств (tap не отпускается, `.muted` на время пересоздания aggregate'а); пересоздание при смене частоты, по `DeviceIsAlive` и `IOStoppedAbnormally`; watchdog: зависший источник -> пересборка движка (2 за 30 с, потом стерео), «оглохший» tap -> новый tap (`SilenceTracker`); автозапуск (только из «Программ», `make install`, Release с hardened runtime перехватывает звук, разрешение спрашивается один раз); хоткей ⌃⌥M на `NSStatusItem`; аудит утечек + SIGTERM (чисто после `pkill`, «Выйти» и выхода из системы); `make lint`; `tonegen`.
  - Системный Spatial Audio AirPods: публичного API отключить его для своего выхода или чужого потока на macOS нет (`intendedSpatialExperience` - только visionOS, SDK 27.2), `AVGameBypassSystemSpatialAudio` не помогает. Каждое переключение режима в Пункте управления перезапускает поток Safari - лечит `SilenceTracker` (звук возвращается за ~5 с). `DeviceHasChanged` только логируется: за тесты 02.12 не пришёл ни разу.
  - Открыто: задержка реакции на поворот (Bluetooth 160 мс + конвейер ~17 мс) - измерить motion-to-sound; задержка видео в браузере с RoomMix (браузер не учитывает наш перехват); классификация наушников эвристическая; tap ловит и `systemsoundserverd` (системные звуки) - решить, исключать ли.
  - В zsh вызывать `/usr/bin/log`, `log` - встроенная команда.
- [x] 8 Редизайн (SPEC §5.1)
  - [x] 8a Компоновка (чеклист проверен 03.12): окно - NavigationSplitView (микшер | план | инспектор) + SwiftUI-toolbar через `sceneBridgingOptions`; «Сбросить положение монитора», «Громкость 100 %», «Поверх других окон», метеринг по клиентам (поповер / окно). Колесо: источник под курсором, над пустым планом - выделенный.
  - [x] 8b Помещение ползунками «Размер» / «Эхо» (чеклист проверен 03.12): V = 20·250^s, ᾱ = 0.9·(0.05/0.9)^e, RT60 по Эйрингу; уровень reverb и `reverbBlend` - плавно (`RoomAcousticsSmoother`), заводской пресет («корзина», RT60 замерены, тест `FactoryReverbTests`) и полка хвоста - по отпусканию под `dipRoom`; пресеты - стартовые точки; `SavedState` v2 + миграция `roomPreset`. «Фон» при выключении возвращает источник на прежнее место (`positionBeforeBackground`, в настройках и сценах).
  - [x] 8c Окно: квадратный канвас + боковая панель (чеклист проверен 03.12): панель - `.inspector` фиксированной ширины 260 pt (источники / выбранный источник / помещение), toolbar разделён по колонкам (над планом - «Сбросить положение головы» ⌘0 и привязка, над панелью - сцены и «поверх окон»); своё выделение строки (системная заливка = цвет ползунка); перетаскивание строки на план; окно 780×520, минимум 640×460 через `sizingOptions = [.minSize]`.
  - [x] 8d Внешний вид (чеклист проверен 03.12): стекло только системное (toolbar, инспектор) + стеклянные подсказки над планом в `GlassEffectContainer`; заголовок окна убран из toolbar (`.toolbar(removing: .title)`); мягкая сетка расстояний, подписи колец на свободной от иконок диагонали (`RoomGeometry.ringLabelCenter`), голова + конус взгляда; состояния иконки (выделен / «Фон» / без звука), анимации перемещения без анимации при перетаскивании; одна типографика (`ValueRow`), сетка `Spacing` 8/12/16, строка источника на две линии; выбор на плане прокручивает панель; «Открытое пространство» первым в меню (`RoomPreset.menuOrder`); VoiceOver; `make snapshots` (Debug, lint-правило 9).

- [x] 9 Приложение в системе (SPEC §5.2)
  - [x] 9a Обычное приложение, пока открыто окно «Комната» (чеклист проверен 03.12): `AppPresence` - `.regular` (Dock, ⌘Tab, Mission Control) пока окно открыто или свёрнуто, `.accessory` после закрытия с возвратом фокуса прежнему приложению; главное меню `RoomMixCommands` (RoomMix с «Открывать при входе» вместо «Настроек», Правка, Комната: ⌘0 / «Поверх» / «Сохранить сцену…», Окно с ⌘W / ⌘M), пустые «Вид» / «Справка» снимает `MainMenuTrimmer`; клик по Dock и повторный запуск показывают окно; свой монитор ⌘0 удалён; «Поверх» - один флаг `store.roomWindowOnTop`, уровень ставит контроллер; диалог сцены на корне окна (`SceneNaming`); название сцены - одна строка до 40 символов (`RoomScene.normalizedName`), старые длинные в меню обрезаются.
  - [x] 9b Stage Manager (проверено 03.12 пользователем и замерами `CGWindowListCopyWindowInfo`): правок не понадобилось - причиной была гипотеза 1 (`.accessory`), её снял 9a. Без «Поверх» окно в своей группе: при переходе в другую - миниатюра в полосе, возвращается кликом; с «Поверх» (`.floating`) - над любой группой; поповер (клик по иконке, ⌃⌥M) группу не переключает и окно не поднимает.
  - [x] 9c Иконка приложения (проверено 03.12): вариант «Кольца» - `RoomMix/AppIcon.icon` (Icon Composer: `icon.json` + 4 SVG-слоя, стекло, светлая / тёмная), `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon`; превью - `make icon`; видна в Dock, Finder, «О программе»; тест `appIconIsCompiled`. Иконка строки меню (04.12) - те же «Кольца» шаблоном: `Assets.xcassets/MenuBarIcon` из `Tools/menubar-icon.py`, тест `menuBarIconIsTemplate`.

- [x] 10 Выверенный дизайн (SPEC §5.3)
  - [x] 10a Метрики и «Выбранный источник» (чеклист проверен 04.12): `UI/Metrics.swift` (`Spacing` 4/8/12/16, `Metrics`), панель 280 pt, `PanelBlock` - кнопки и сегменты regular на всю ширину, 8 pt между ними и между блоками; индикатор уровня в раскладке, рамка выделения 8 pt со всех сторон; снимок `mixerSource`.
  - [x] 10b Сквозной проход (чеклист проверен 04.12): меню пресета на всю ширину, все ползунки `Metrics.sliderSize`; подсказки списка - `SourcesHints` (одни в поповере и панели, про наушники - «Без наушников - только стерео» в одну строку); процент и mute одного цвета в поповере и окне (`.plain`); снимок поповера без заголовка; канвас и бейдж на шкале; lint-правило 10 (числа в `padding` / `spacing` / `offset` в `RoomMix/UI`).

## Известные подводные камни
- После смены выходного устройства старый `AVAudioEnvironmentNode` перестаёт опрашивать новые входы (колонки -> AirPods: комната молчит, overflow растёт). Environment пересоздаётся в `SpatialEngine.setOutputDevice` (`resetEnvironmentIfIdle`). Пересоздание одного канала это не лечит - watchdog пересобирает движок целиком, после 2 неудач за 30 с источник уходит в стерео (`roomFailed`).
- Bluetooth с IO-буфером 256 кадров: HAL пишет `safety_violation` / `Audio IO Overload` 10-35 раз в минуту - гличи. Для Bluetooth буфер 512 (`SpatialEngine.preferredBufferFrames(transport:)`). Выход aggregate'ов выключен через `kAudioDevicePropertyIOProcStreamUsage` - иначе HAL гоняет для него лишний IO-контекст с тишиной. Проверка: `/usr/bin/log show --last 10m --predicate 'process == "coreaudiod" AND eventMessage CONTAINS "Audio IO Overload thread"'`.
- Под `make test` приложение - только хост тест-бандла (`AppDelegate.isRunningTests`): звук, status item, хоткей и `state.json` не трогаются.
- Наши tap'ы и aggregate'ы приватные: в Audio MIDI Setup их не видно никогда. Утечки - по логу `audit stop` (`LeakAudit`); список устройств HAL обновляется с задержкой, поэтому аудит пересканирует до 100 мс.
- `pkill` шлёт SIGTERM, при котором `willTerminate` не приходит - его переводит в `terminate` `TerminationSignals`.
- `SMAppService.mainApp` регистрирует путь текущего .app: автозапуск включается только у копии в «Программах».
- `AVAudioEngine.connect(_:to:format:)` устарел в macOS 27 - `connectNode(_:to:format:)` с `throws`.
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
- Приложение перезапустило свой аудиопоток (Safari при смене режима Spatial Audio) - tap может навсегда «оглохнуть»: IOProc идёт, в буферах нули. Лечит только новый tap; детектор - счётчик `audibleFrames` кольца.
- `listenerAngularOrientation`: yaw > 0 - поворот слушателя вправо; у CoreMotion yaw > 0 - влево (`HeadPose`, тест `listenerYawSign`).
- Фильтр reverb Environment (`reverbParameters.filterParameters`: gain, frequency) AUSpatialMixer меняет без сглаживания: любое изменение, даже 0,1 дБ, - щелчок. Только скачком под `dipRoom`. `reverbParameters.level` и `reverbBlend` сглаживаются самим движком. Покрыто `SpatialEngineRoomTests.roomSlidersDoNotClick`.
- `AVAudioPlayerNode.play()` устарел в macOS 27 - `playAudio()` с `throws`.
- Боковая колонка окна - только `.inspector`: своя колонка в `HStack` не видна toolbar'у, его кнопки раскладываются по всей ширине и пересекают линию раздела. Кнопки из `.toolbar` внутри инспектора встают над ним.
- Окно `NSHostingController` с `sizingOptions = []` игнорирует `contentMinSize` - сжимается до кнопок светофора. Минимум - `.frame(minWidth:minHeight:)` в SwiftUI + `sizingOptions = [.minSize]`.
- `String(format: "%g", locale: ru_RU)` теряет ведущий ноль («+,25»). Для чисел в подписях - `FormatStyle`.
- SwiftUI `.position(...)` растягивает вид на всего родителя: модификаторы после него (`onHover`, `help`, жесты) ловят курсор по всему канвасу. `.position` - последним (`SourceBadge`).
- `screencapture -l` после выдачи «Запись экрана» работает только после перезапуска приложения, из которого он вызван. `cacheDisplay` окна не заменяет его: инспектор и материалы выходят пустыми.
- Строка sidebar-`List` ограничивает текст одной линией (и `Label`, и `Text` с `fixedSize`) - многострочному нужен явный `.lineLimit(n)`.
- `ScrollViewProxy.scrollTo` по id на `Section` в `List` не работает - id на строку внутри; секция, появившаяся в том же обновлении, раскладывается позже - прокрутка с задержкой.
- `Slider` в строке `List` без `.labelsHidden()` оставляет слева место под подпись: дорожка сдвигается относительно соседних элементов (индикатор уровня).
- Сегменты `Picker(.segmented)` с `buttonSizing(.flexible)` равной ширины по самому широкому: regular «Нет / Предмет / Стена» (~242 pt) шире строки панели 260 pt (~228 pt) и вылезают за край; `frame(maxWidth:)` и `buttonSizing(.automatic)` их не сжимают. Поэтому панель 280 pt (`RoomPanel.width`): уже нельзя, пока контролы regular.
- `Menu` с `.menuStyle(.button)` в поповере (`NSHostingController` с `preferredContentSize`) зацикливает раскладку: `NSGenericException` в `NSDisplayCycleFlush`, процесс падает (с `fixedSize` - всегда, без него - в зависимости от соседей). Меню в поповере - только `.borderlessButton` + `fixedSize`. То же даёт `.ignoresSafeArea()` у корня с `preferredContentSize` - отступ под заголовок снимают `safeAreaRegions = []`.
- `.buttonStyle(.borderless)` в поповере красит подпись и значок вторичным цветом, в sidebar-`List` окна - основным, `foregroundStyle` не помогает. Где цвет должен совпадать - `.plain` (+ `contentShape`, иначе клик только по контуру значка).
- Отступы и размеры UI - только `Spacing` / `Metrics` (`UI/Metrics.swift`). Составной элемент (ползунок + индикатор) - в раскладке, не `overlay` + `offset`: иначе рамки и поля считают его край неправильно.
- `/Applications/Safari.app` - символическая ссылка: `NSWorkspace.icon(forFile:)` рисует на иконке стрелку псевдонима. Путь - через `resolvingSymlinksInPath()`.
- Приложение, запущенное из терминала (`open`), не становится активным, пока фронтом другое: окно на снимках неактивно (серые кнопки окна).
- RoomMix запускается агентом (`LSUIElement`), `AppPresence` переключает `.regular` (окно «Комната» открыто или свёрнуто) / `.accessory` (закрыто). Политику - до показа окна; `.accessory` - на следующем проходе run loop после `windowWillClose`, затем фокус последнему активному чужому приложению (`yieldActivation` + `activate(from:)`). Снимки и хост тестов `AppPresence` не получают.
- Главное меню строит SwiftUI из `.commands` сцены `Settings` (`RoomMixCommands`), и у агента тоже - просто не видно. Системные пункты по-русски только при `developmentLanguage: ru` в `project.yml`. Пустые группы (`CommandGroup(replacing:) {}`) убирают «Файл», но «Вид» и «Справка» остаются пустыми - их снимает `MainMenuTrimmer` (меню без своих команд). Без «Файла» AppKit сам кладёт «Закрыть ⌘W» в «Окно»; вкладки окна выключены (`tabbingMode = .disallowed`), иначе их пункты попадают в «Вид» и «Окно».
- Пункты SwiftUI-меню (состав и `isEnabled`) обновляются при открытии меню: дамп `NSApp.mainMenu` из кода показывает устаревшее. Проверять - открывая меню.
- Повторный `open RoomMix.app` у запущенного RoomMix = reopen (`applicationShouldHandleReopen`): показывает окно «Комната» - удобно для проверки из терминала. Тип приложения: `lsappinfo list | grep -A5 '"RoomMix"'` (`UIElement` / `Foreground`).
- Stage Manager не группирует окна агента (`.accessory`) - отсюда «окно висит поверх чужих групп» до 9a. У `.regular` окно уровня `.normal` с `collectionBehavior` по умолчанию живёт в своей группе. У окна с уровнем не `.normal` поведение по умолчанию - `transient` + `ignoresCycle` (`NSWindow.h`): с «Поверх» (`.floating`) Stage Manager его не группирует, и оно видно над любой группой - так и задумано.
- Окно `NSPopover` (`_NSPopoverWindow`) - `nonactivatingPanel`: `NSApp.activate()` в `showPopover` не поднимает окно «Комната» и не переключает группу Stage Manager.
- Синтетическое ⌃⌥M от computer-use до Carbon-хоткея не доходит - поповер проверять кликом по иконке в строке меню (тот же `showPopover`).
- Иконка - `.icon` (Icon Composer) без GUI: `icon.json` (`fill`, `groups` -> `layers` с `image-name`, `glass`, `opacity`, `fill-specializations`) + `Assets/*.svg`. Рендер превью - `ictool` из `Icon Composer.app/Contents/Executables` (`xcrun ictool` - это actool, `--export-image` не знает). В тёмной теме светлые и серые слои система перекрашивает в цвет фона - белым нужна `fill-specializations` с `"appearance": "dark"`; заливка заменяет и альфу SVG, поэтому полупрозрачность - `opacity` слоя.
- Dock держит старую иконку (заглушку), пока работает процесс, запущенный до регистрации новой: `touch RoomMix.app`, `lsregister -f RoomMix.app` (`/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister`) и перезапуск RoomMix. Одного `killall Dock` мало.
- Полоса Stage Manager (WindowManager) берёт иконку из кэша по пути бандла: после появления иконки копия в «Программах» показывала там заглушку, а Dock, `NSWorkspace.icon(forFile:)` и та же сборка по другому пути - правильную. `ditto` в `make install` сохраняет старый mtime `.app` (Xcode его не обновляет), поэтому `make install` делает `touch` + `lsregister -f`. `killall WindowManager`, снятие регистраций старых копий из Корзины, `LSUIElement`, hardened runtime и SwiftUI-цикл ни при чём (проверено тестовыми приложениями 04.12).
