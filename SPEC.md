# RoomMix - спецификация

Персональный микшер звука для macOS 27 с "виртуальной комнатой" для наушников.
Сборка только для себя: без App Store, без sandbox, подпись своей Apple ID / Developer ID.

---

## 1. Функции

### 1.1 Микшер (работает на любом выходе)
- Список приложений, которые сейчас воспроизводят звук (иконка + имя), появляются и исчезают в реальном времени.
- Для каждого: слайдер громкости 0-150 %, mute, индикатор уровня (RMS/peak).
- Хелперы браузеров (Chrome Helper, Safari WebContent и т.п.) группируются под родительским приложением.
- Настройки сохраняются по bundle ID и применяются при следующем запуске приложения.
- Мастер-громкость = системная громкость (клавиши F11/F12 продолжают работать).

### 1.2 Виртуальная комната (только наушники)
- Переключатель режима у каждого приложения: `Микшер` (обычное стерео) / `Комната` (3D-источник).
- Окно "Комната": вид сверху, слушатель в центре, приложения-источники перетаскиваются мышью.
- Высота источника (ниже / на уровне ушей / выше) - колесо мыши или модификатор при перетаскивании.
- Пресеты помещения: Небольшая комната, Гостиная, Кафе, Зал, Открытое пространство.
- Пресет источника "Фон": автоматически ставит источник за пределы критического расстояния, приглушает верха и сглаживает пики, чтобы звук создавал атмосферу, но не отвлекал.
- Режимы привязки сцены:
  - `К экрану` (по умолчанию) - комната закреплена относительно Mac, голова поворачивается внутри неё (как Spatial Audio у AirPods).
  - `К голове` - сцена поворачивается вместе с головой.
- Если выход не наушники - режим "Комната" недоступен, источники автоматически переходят в стерео.

### 1.3 Дизайн
- Menu bar-приложение (без иконки в Dock), поповер шириной ~320 pt, глобальный хоткей ⌃⌥M.
- Один экран на поповер (быстрый доступ): список приложений, внизу кнопка "Комната" и выбор устройства вывода.
- Окно "Комната" - центр управления (~820x520, меняет размер): слева микшер, в центре план комнаты, справа инспектор
  (выбранный источник, помещение); в toolbar - привязка сцены, "Сбросить положение монитора", сцены,
  "Поверх других окон", инспектор. Всё, что есть в поповере, есть и в окне.
- У каждого источника процент громкости - кнопка "Громкость 100 %".
- Системные материалы и Liquid Glass, SF Symbols, без кастомных цветов, кроме акцента источников.
- Никаких настроек, которые нужны "один раз": всё лишнее спрятано в контекстное меню строки.

---

## 2. Архитектура

```
App (AppDelegate: NSStatusItem + NSPopover, NSWindow комнаты, хоткей ⌃⌥M)
 ├─ UI
 │   ├─ MixerPopoverView         список приложений, слайдеры, mute, уровни (быстрый доступ)
 │   ├─ RoomWindowView           центр управления: MixerSidebar | RoomCanvas | RoomInspector + toolbar
 │   └─ SettingsMenu             автозапуск, подсказка хоткея (меню, не окно)
 ├─ State
 │   ├─ AppAudioStore (@Observable)   источники, громкость, режим, позиция
 │   └─ PersistenceStore             JSON в Application Support по bundle ID + сцены
 ├─ Audio
 │   ├─ ProcessMonitor           kAudioHardwarePropertyProcessObjectList, piro-листенеры
 │   ├─ ProcessTapSource         1 tap на приложение (CATapMutedWhenTapped)
 │   ├─ TapAggregateDevice       приватный aggregate device со списком tap'ов, IOProc
 │   ├─ RingBuffer               lock-free SPSC, Float32
 │   ├─ SpatialEngine            AVAudioEngine: SourceNode -> (Mixer | Environment) -> output
 │   ├─ AcousticsModel           чистые функции: расстояние -> gain, LPF, reverb send
 │   └─ OutputDeviceMonitor      смена устройства, тип (наушники / колонки)
 └─ Motion
     └─ HeadTracker / HeadPose   isListenerHeadTrackingEnabled или CMHeadphoneMotionManager (fallback)
```

### 2.1 Путь сигнала
1. `ProcessMonitor` находит процесс, который выводит звук.
2. `ProcessTapSource` создаёт `CATapDescription(stereoMixdownOfProcesses:)` с `muteBehavior = .mutedWhenTapped` - оригинальный звук приложения глушится, двойного звука нет.
3. `TapAggregateDevice` - приватный aggregate device (`kAudioAggregateDeviceIsPrivateKey`, `kAudioAggregateDeviceTapListKey`, `TapAutoStart`), основной саб-девайс = текущий выход (для синхронизации клоков).
4. IOProc aggregate-устройства пишет сэмплы каждого tap'а в свой `RingBuffer`. В realtime-потоке: без аллокаций, без локов, без Swift-рефкаунтинга, без логов.
5. `SpatialEngine` (AVAudioEngine):
   - на каждое приложение `AVAudioSourceNode`, читающий из `RingBuffer`;
   - режим `Микшер` -> `AVAudioMixerNode` (gain) -> `mainMixerNode`;
   - режим `Комната` -> даунмикс в моно (или 2 моно-точки для "широкого" источника) -> `AVAudioUnitEQ` (LPF) -> `AVAudioEnvironmentNode`.
   - Важно: `AVAudioEnvironmentNode` пространственно обрабатывает только **моно**-входы.
6. Выход движка -> устройство вывода (наушники).

Свой процесс исключается из tap'ов. Целевая задержка: <= 30 мс end-to-end.

### 2.2 Пространственный звук
- `AVAudioEnvironmentNode`:
  - `renderingAlgorithm = .HRTFHQ` (или `.auto`), `outputType = .headphones`;
  - `isListenerHeadTrackingEnabled = true` - нужен entitlement `com.apple.developer.coremotion.head-pose`;
  - персональный профиль Spatial Audio - entitlement `com.apple.developer.spatial-audio.profile-access`;
  - ключ `AVGameBypassSystemSpatialAudio` в Info.plist, чтобы системный Spatial Audio не обрабатывал наш выход повторно.
- Fallback, если entitlement недоступен при личной подписи: `CMHeadphoneMotionManager` -> вручную `listenerAngularOrientation` (yaw/pitch/roll), сглаживание ~20 мс.
- v2 (опционально): перейти на PHASE (`PHASEPushStreamNode`) ради геометрической окклюзии и ранних отражений.

### 2.3 Акустическая модель (`AcousticsModel`)
Чистые функции, покрыты юнит-тестами.

| Эффект | Формула | Реализация |
|---|---|---|
| Затухание с расстоянием (закон обратных квадратов) | `L(r) = L0 - 20·log10(r / r0)` -> -6 дБ на удвоение | `distanceAttenuationParameters`: `.inverse`, `referenceDistance = 1 м`, `maximumDistance = 15 м` |
| Время реверберации (Сэбин) | `RT60 = 0.161 · V / A` | задаёт выбор пресета `reverbParameters` |
| Критическое расстояние | `r_c ≈ 0.057 · √(V / RT60)` | за `r_c` отражённый звук громче прямого -> источник "уходит на фон" |
| Ощущение удалённости | `DRR = 20·log10(r_c / r)` | `reverbBlend` растёт с расстоянием |
| Поглощение верхов (перцептивно) | `fc(r) = clamp(18 кГц · (1 м / r)^0.5, 3 кГц, 18 кГц)` | `AVAudioUnitEQ` low-pass на источник |
| Направление, ITD/ILD | HRTF | `AVAudioEnvironmentNode` |
| Препятствие | `obstruction` / `occlusion` в дБ | опция "за стеной" у источника |

Пресет "Фон": `r = max(r_c · 1.5, 3 м)`, источник сзади-сбоку (азимут 120-160°), LPF по формуле, мягкий компрессор (`AVAudioUnitEffect` Dynamics Processor, ratio ~3:1), чтобы резкие звуки не цепляли внимание.

### 2.4 Определение наушников
- `kAudioDevicePropertyTransportType` (Bluetooth / USB / built-in) + `kAudioDevicePropertyDataSource` (`hdpn` для разъёма 3.5 мм).
- AirPods / Beats определяются по Bluetooth + имени модели; head tracking доступен только им.
- При смене устройства: пересоздать aggregate device и перезапустить движок без щелчков (fade 20 мс).

---

## 3. Разрешения и подпись

| Что | Где |
|---|---|
| Доступ к системному звуку (TCC) | `NSAudioCaptureUsageDescription` в Info.plist |
| Датчики движения AirPods (fallback) | `NSMotionUsageDescription` |
| Head tracking в AVAudioEngine | entitlement `com.apple.developer.coremotion.head-pose` |
| Персональный HRTF | entitlement `com.apple.developer.spatial-audio.profile-access` |
| Без sandbox | `com.apple.security.app-sandbox = false` |
| Без иконки в Dock | `LSUIElement = YES` |

Проект генерируется через XcodeGen (`project.yml`), чтобы Claude Code не редактировал `.pbxproj` руками. Подпись: Automatic, Team ID из `Config/Local.xcconfig` (не коммитится).

---

## 4. Структура репозитория

```
RoomMix/
├─ CLAUDE.md
├─ SPEC.md
├─ project.yml                  XcodeGen
├─ Makefile                     gen / build / test / lint / run / install / tonegen
├─ Config/
│  ├─ Base.xcconfig
│  └─ Local.xcconfig.example    DEVELOPMENT_TEAM=...
├─ RoomMix/
│  ├─ App/                      RoomMixApp, AppDelegate, StatusBarController, RoomWindowController,
│  │                            GlobalHotKey, LoginItem, TerminationSignals, Info.plist, entitlements
│  ├─ UI/
│  │  ├─ Mixer/                 MixerPopoverView, MixerSidebar, AppRowView, LevelMeterView
│  │  ├─ Room/                  RoomWindowView, RoomCanvas, RoomInspector, SourceBadge, ListenerView, SceneMenu
│  │  └─ Settings/              SettingsMenu
│  ├─ State/                    AppAudioStore, MixerChannel, AudioSource, RoomPosition, LevelMeter, PersistenceStore
│  ├─ Audio/
│  │  ├─ CoreAudio/             ProcessMonitor, ProcessInfoResolver, ProcessTapSource, TapAggregateDevice,
│  │  │                         AudioObject+Helpers, LeakAudit
│  │  ├─ Engine/                SpatialEngine, SourceNodeFactory, SourceRenderer, SourceStream, RingBuffer,
│  │  │                         PositionSmoother, LatencyProbe, SourceWatchdog
│  │  ├─ Acoustics/             AcousticsModel, RoomPresets
│  │  └─ Devices/               OutputDeviceMonitor, OutputKind
│  └─ Motion/                   HeadTracker, HeadPose, SpatialEntitlements
├─ RoomMixTests/                AcousticsModelTests, RingBufferTests, PersistenceTests (+ сцены, watchdog), ...
└─ Tools/
   ├─ lint.sh                   автоматическая проверка правил CLAUDE.md
   └─ tonegen/                  CLI: тон / розовый шум / щелчки для ручной проверки позиций
```

---

## 5. Этапы (каждый = отдельная сессия Claude Code + коммит)

| # | Этап | Готово, когда |
|---|---|---|
| 0 | Каркас: XcodeGen, menu bar, Info.plist, entitlements, Makefile | `make run` показывает иконку в строке меню |
| 1 | `ProcessMonitor`: список звучащих приложений, группировка хелперов | список обновляется при старте/паузе Music и Safari |
| 2 | MVP-микшер: tap + aggregate + gain + mute (без AVAudioEngine) | громкость Music и Safari меняется независимо, без щелчков |
| 3 | Перевод на `SpatialEngine`: RingBuffer -> SourceNode -> Mixer | поведение как в этапе 2, задержка <= 30 мс |
| 4 | Комната: EnvironmentNode, UI канваса, перетаскивание, пресеты | источник слева слышен слева, отдаление делает тише |
| 5 | Акустика: `AcousticsModel`, LPF, reverb blend, пресет "Фон", тесты | тесты зелёные, "Фон" не отвлекает на слух |
| 6 | Head tracking + персональный HRTF + bypass системного Spatial Audio | при повороте головы источник остаётся на месте |
| 7 | Полировка: сохранение, смена устройств, уровни, автозапуск, хоткеи | неделя ежедневного использования без сбоев |
| 8 | Редизайн (§5.1): 8a компоновка и функции, 8b помещение ползунками, 8c внешний вид | всё управление доступно из окна без поповера, помещение задаётся ползунками без щелчков, вид - Liquid Glass |

### 5.1 Этап 8 - редизайн

Окно «Комната» становится главным центром управления: микшер + комната + помещение. Поповер остаётся
быстрым доступом (громкость, mute, Микшер/Комната, кнопка «Комната»). Всё, что есть в поповере, есть и в окне.
Три подэтапа, каждый со своим планом, проверкой и коммитом `stage 8a/8b/8c: ...`.

#### 8a - компоновка окна и недостающие функции
- Окно ~820×520 pt, меняет размер (минимум ~640×420), положение и размер запоминаются. Три зоны:
  - слева боковая панель **«Микшер»**: все звучащие приложения - иконка, имя, громкость 0-150 %, mute,
    Микшер/Комната, индикатор уровня (та же строка, что в поповере, общий компонент);
  - в центре канвас комнаты (вид сверху, квадрат по меньшей стороне);
  - справа инспектор (показать/скрыть кнопкой в toolbar): раздел **«Источник»** для выбранного источника
    (высота, «Фон», препятствие, «Вернуть в микшер» - то, что сейчас спрятано в контекстном меню и колесе мыши)
    и раздел **«Помещение»** (до 8b там остаётся выбор пресета).
- Выбор источника общий: клик по строке микшера или по иконке на канвасе выделяет его в обоих местах.
- Toolbar окна (системный, SwiftUI `.toolbar` через `NSHostingController.sceneBridgingOptions`):
  привязка сцены (К экрану / К голове), **«Сбросить положение монитора»**, сцены, «Поверх других окон», инспектор.
- **«Сбросить положение монитора»** - явная кнопка в toolbar (`HeadTracker.recenter()`): текущее направление
  головы становится направлением на экран. Активна, только когда датчики головы шлют данные и сцена «К экрану»;
  иначе неактивна с подсказкой почему. Двойной клик по слушателю остаётся как ускоритель.
- **«Громкость 100 %»** у каждого источника - в окне и в поповере: процент громкости - кнопка, клик возвращает 100 %
  (ramp как у слайдера). Пока громкость 100 %, кнопка выглядит как обычный текст.
- Без наушников микшер в окне работает полностью; вместо канваса - «Нужны наушники», инспектор «Источник» неактивен.
- Индикаторы уровня обновляются, пока виден поповер **или** окно (не свёрнуто и не закрыто).
- «Поверх других окон» (SPEC §1.3): переключатель уровня окна, сохраняется между запусками.

#### 8b - помещение ползунками
Пресеты заменяются двумя ползунками; пресеты остаются меню «Как…» (стартовые точки, выставляют оба ползунка).
Текущее состояние подписывается названием пресета, если совпадает, иначе «Своё».

| Ползунок | Диапазон | Что задаёт |
|---|---|---|
| **Размер** | объём V = 20…20 000 м³, логарифмическая шкала; подпись «≈ N м³» | V; площадь стен S ≈ 6,25·V^(2/3) (пропорции 1 : 1,5 : 2) |
| **Эхо** (коэффициент отражения) | 0…100 %; подпись «реверберация N с» | средний коэффициент поглощения α = α_max·(α_min/α_max)^e, α_min ≈ 0,03, α_max ≈ 0,99 (экспонента: шаг ползунка ≈ равный шаг RT60 на слух) |

Пересчёт - только в `AcousticsModel`, чистые функции с тестами:
- `RT60 = 0.161·V / (−S·ln(1−α))` (Эйринг: при малых α совпадает с Сэбином, при α -> 1 даёт 0 - нужно для
  «открытого пространства», где Сэбин не работает); ограничение 0,1…8 с;
- `r_c = 0.057·√(V / RT60)` -> `reverbBlend` источников (как сейчас) и место «Фона»;
- уровень reverb Environment из RT60 (больше эха - громче хвост; при эхе 0 % reverb фактически выключен);
- фильтр reverb из α (мягкая комната - тёмный хвост: срез ниже);
- заводской пресет reverb - корзина по (V, RT60) с гистерезисом.

Что движок может менять плавно, а что скачком (проверено по заголовкам `AVAudioEnvironmentNode.h` SDK 27.2 и
по дереву параметров AUSpatialMixer во время выполнения):
- плавно, на лету: `reverbParameters.level` (−40…40 дБ), `reverbParameters.filterParameters`
  (`frequency`, `bandwidth`, `gain`, `filterType`, `bypass`), `reverbBlend` источника;
  есть ли внутренний ramp - проверить offline-рендером; если нет, наш ramp шагами ≤ 0,5 дБ;
- только скачком: `loadFactoryReverbPreset` (длина хвоста / «размер» помещения). Параметров decay time или
  size у reverb Environment нет. Переключение корзины - под `dipRoom` и только по отпусканию ползунка.
- Отдельный `AUReverb2` (есть на macOS, с `DecayTimeAt0Hz`) дал бы непрерывный RT60, но это send-reverb вне
  Environment - другая архитектура; в этап 8 не входит.

«Фон» переезжает на новое критическое расстояние по отпусканию ползунка, не во время перетаскивания.
Сохранение: `SavedState` v2 - `room { volume, echo }` вместо `roomPreset` (и в сценах); старый `roomPreset`
при чтении превращается в эквивалентные V и эхо.

#### 8c - внешний вид
- Liquid Glass по правилам SDK: системные панели (sidebar, toolbar, инспектор) - стекло от системы;
  свои плавающие элементы на канвасе - `glassEffect` внутри одного `GlassEffectContainer`; кнопки - `.buttonStyle(.glass)`.
  Стекло только на управляющем слое, не на содержимом (канвас, список).
- Канвас: аккуратнее кольца и подписи расстояний, выделенный источник, подсказка-ориентир «экран» сверху,
  плавные анимации появления / ухода источников.
- Типографика: системные стили (`.headline`, `.callout`, `.caption`), моноширинные цифры у значений,
  выравнивание по общей сетке; без кастомных цветов, кроме акцента источника.
- Поповер в том же визуальном языке, ширина ~320 pt.

Каждый подэтап обновляет затронутые разделы §1-§4 (функции, архитектура, формулы, структура репозитория).

---

## 6. Ручная проверка (Claude Code не слышит звук)
После этапов 2-6 Claude выдаёт короткий чеклист прослушивания, пользователь отвечает "ок" / описывает проблему:
- нет двойного звука и щелчков при движении слайдера;
- источник на 90° слева звучит слева, на 180° - сзади (а не в голове);
- при отдалении становится тише, глуше и "дальше", а не просто тише;
- при повороте головы с AirPods сцена стоит на месте;
- при отключении наушников все источники переходят в стерео без тишины.
