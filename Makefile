# Работает и при xcode-select, указывающем на CommandLineTools.
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer

SCHEME  := RoomMix
DERIVED := build
APP     := $(DERIVED)/Build/Products/Debug/RoomMix.app
XCB_ANY := xcodebuild -project RoomMix.xcodeproj -scheme $(SCHEME) \
           -destination 'platform=macOS' -derivedDataPath $(DERIVED)
XCB     := $(XCB_ANY) -configuration Debug
RELEASE_APP := $(DERIVED)/Build/Products/Release/RoomMix.app
INSTALL_DIR := /Applications
TONEGEN := $(DERIVED)/Build/Products/Debug/tonegen
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: gen build test lint run install tonegen snapshots icon clean

gen:
	xcodegen generate --quiet

build: gen
	$(XCB) build

test: gen
	$(XCB) test

# Правила CLAUDE.md, которые проверяются автоматически (см. Tools/lint.sh).
lint:
	Tools/lint.sh

run: build
	@pkill -x RoomMix || true
	open "$(APP)"

# Release-копия в /Applications: для ежедневного использования и автозапуска (SMAppService).
# ditto сохраняет mtime бандла (Xcode его не обновляет), и кэш иконок, привязанный к пути, не замечает
# новую иконку: полоса Stage Manager показывала заглушку. touch + lsregister -f сбрасывают его (и Dock).
install: gen
	$(XCB_ANY) -configuration Release build
	@pkill -x RoomMix || true
	rm -rf "$(INSTALL_DIR)/RoomMix.app"
	ditto "$(RELEASE_APP)" "$(INSTALL_DIR)/RoomMix.app"
	touch "$(INSTALL_DIR)/RoomMix.app"
	$(LSREGISTER) -f "$(INSTALL_DIR)/RoomMix.app"
	open "$(INSTALL_DIR)/RoomMix.app"

# Тестовый сигнал для ручной проверки позиций: make tonegen ARGS="clicks 20"
tonegen: build
	"$(TONEGEN)" $(ARGS)

# Снимки окна в build/snapshots (светлая и тёмная тема, фейковые источники, без звука).
snapshots: build
	Tools/snapshot.sh

# Превью иконки RoomMix/AppIcon.icon в build/icon-options: PNG 1024 и 32, светлая и тёмная тема.
icon:
	Tools/icon.sh

clean:
	rm -rf $(DERIVED) RoomMix.xcodeproj
