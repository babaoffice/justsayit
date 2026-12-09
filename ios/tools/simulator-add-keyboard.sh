#!/usr/bin/env bash
# Adds the JustSayIt keyboard to a simulator's keyboard list (the same as Settings > General > Keyboard > Add New Keyboard),
# and shows the on-screen keyboard. Usage: tools/simulator-add-keyboard.sh [simulator UDID or "booted"]
set -euo pipefail
SIM="${1:-booted}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
KB="com.kennylim.justsayit.ios.keyboard"
xcrun simctl spawn "$SIM" defaults write .GlobalPreferences AppleKeyboards -array \
  "en_US@sw=QWERTY;hw=Automatic" "emoji@sw=Emoji" "$KB"
xcrun simctl spawn "$SIM" defaults write .GlobalPreferences AppleKeyboardsExpanded -int 1
# a soft keyboard even though the Mac has one
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false 2>/dev/null || true
echo "keyboard list updated; restart the simulator app (or 'simctl shutdown/boot') if it does not show up"
