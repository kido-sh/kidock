# Copyright (c) 2027 The KiDock authors
# SPDX-License-Identifier: Apache-2.0

DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

BUILD_DIR ?= build
IOS_MIN ?= 16.0
IOS_CHECK_FLAGS := -arch arm64 -mios-version-min=$(IOS_MIN) -O2 -Wall -Wextra -Werror \
	-Wunguarded-availability -Wunguarded-availability-new -Wframe-larger-than=8192 \
	-DKIDOCK_BUILD_PROFILE=KIDOCK_PROFILE_SIDELOAD -I include -I input -I shell

.PHONY: all fetch-core app ipa tipa check clean

all: ipa

fetch-core:
	@./scripts/fetch-kidock-core.sh

app:
	@./scripts/build.sh --app

ipa:
	@./scripts/build.sh --unsigned-ipa "$(BUILD_DIR)/KiDock-unsigned.ipa"

tipa:
	@./scripts/build.sh --trollstore-tipa "$(BUILD_DIR)/KiDock-TrollStore.tipa"

check:
	@plutil -lint shell/resources/Info.plist
	@plutil -lint shell/resources/KiDock.entitlements
	@plutil -lint shell/resources/entitlements-trollstore.plist
	@python3 -c 'import json, plistlib, subprocess; pl = plistlib.load(open("shell/resources/Info.plist", "rb")); assert pl["MinimumOSVersion"] == "16.0"; ts = plistlib.load(open("shell/resources/entitlements-trollstore.plist", "rb")); assert set(ts.keys()) == {"application-identifier", "get-task-allow", "com.apple.developer.kernel.increased-memory-limit", "com.apple.developer.kernel.extended-virtual-addressing"}; json.load(open("shell/resources/Assets.xcassets/Contents.json")); sips = subprocess.check_output(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", "shell/resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"], text=True); assert "pixelWidth: 1024" in sips and "pixelHeight: 1024" in sips and "hasAlpha: no" in sips; print("[PASS] plists and AppIcon checks")'
	@mkdir -p "$(BUILD_DIR)/check_obj"
	@for s in input/kidock_input_core.c input/kidock_touch_input.c input/kidock_virtual_controls_core.c input/kidock_hud_layout.c shell/kidock_icns_parser.c; do \
		xcrun -sdk iphoneos clang $(IOS_CHECK_FLAGS) -c "$$s" -o "$(BUILD_DIR)/check_obj/$$(echo $$s | tr '/' '_').o"; \
	done
	@for s in input/kidock_input_bridge.m input/kidock_input_dispatch.m shell/kidock_menu_bridge.m shell/kidock_panel_bridge.m shell/kidock_memory_guard.m shell/kidock_app_catalog.m shell/kidock_icon_loader.m shell/kidock_settings.m shell/kidock_symbol_report.m shell/kidock_settings_vc.m shell/kidock_virtual_controls.m shell/kidock_virtual_gamepad_bridge.m shell/kidock_hud_widgets.m shell/kidock_hud_overlay.m shell/kidock_soft_keyboard.m shell/kidock_control_popover.m shell/kidock_guest_host_vc.m shell/kidock_launchpad_views.m shell/kidock_launchpad_vc.m shell/kidock_shell_app.m; do \
		xcrun -sdk iphoneos clang $(IOS_CHECK_FLAGS) -fobjc-arc -c "$$s" -o "$(BUILD_DIR)/check_obj/$$(echo $$s | tr '/' '_').o"; \
	done
	@echo "[PASS] Apache-2.0 shell and input layer compile cleanly for arm64-apple-ios$(IOS_MIN)"

clean:
	@rm -rf "$(BUILD_DIR)"
