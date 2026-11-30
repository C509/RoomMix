# Работает и при xcode-select, указывающем на CommandLineTools.
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer

SCHEME  := RoomMix
DERIVED := build
APP     := $(DERIVED)/Build/Products/Debug/RoomMix.app
XCB     := xcodebuild -project RoomMix.xcodeproj -scheme $(SCHEME) -configuration Debug \
           -destination 'platform=macOS' -derivedDataPath $(DERIVED)

.PHONY: gen build test run clean

gen:
	xcodegen generate --quiet

build: gen
	$(XCB) build

test: gen
	$(XCB) test

run: build
	@pkill -x RoomMix || true
	open "$(APP)"

clean:
	rm -rf $(DERIVED) RoomMix.xcodeproj
