# Shan Shui Animated Wallpaper

An endless Chinese ink landscape that drifts slowly across your Mac desktop. Mountains, mist, water and trees, a new scene each time. A tiny menu-bar app, native, with very low CPU use.

**→ [samuapps.dev/shan-shui](https://samuapps.dev/shan-shui/)**

## Download

Get it on the [Mac App Store](https://apps.apple.com/app/shan-shui-animated-wallpaper/id6824972219), or build it from source (below).

Requires macOS 26 or later. Tested in depth on macOS 27 only.

## Use

1. Open the app. A 山水 item appears in the menu bar.
2. Use it to Pause, change Speed and Density, export the current frame as a PNG, or quit.
3. The landscape runs on every connected display. It pauses by itself when the screen is locked or the Mac sleeps.

To start it at login, turn on More → Open at Login in the menu.

## Lock screen

**Show on Lock Screen** in the menu puts a still picture of the landscape on the lock screen. It replaces your wallpaper with a plain paper picture, and asks you first. Then turn on **Show on all Spaces** in System Settings → Wallpaper. To go back, turn the option off and choose your old wallpaper there.

**To animate it**, add the free lock screen plug-in. It is not in the App Store, because macOS has no public API for this. It needs the app, an Apple silicon Mac and macOS 26 or later.

1. Download **Shan Shui Lock Screen** from [Releases](https://github.com/samuthekid/shan-shui-animated-wallpaper/releases), move it to Applications and open it once.
2. In the menu of the app, turn on **Show on Lock Screen**. Keep the app running.
3. In System Settings → Wallpaper, choose **Shan Shui Lock Screen** and turn on **Show on all Spaces**.
4. Lock your Mac.

To go back, choose another wallpaper. To uninstall, choose another wallpaper first, then move the plug-in to the Trash. A macOS update can break the plug-in. The app then goes on without it.

## Privacy

No data is collected and the app uses no network. See the [privacy policy](https://samuapps.dev/shan-shui/privacy).

## Build from source

```bash
git clone --recurse-submodules https://github.com/samuthekid/shan-shui-animated-wallpaper
cd shan-shui-animated-wallpaper
bash build.sh
open build/ShanShui.app
```

Requires the Xcode command line tools (`xcode-select --install`). For the Mac App Store release: `xcodegen generate`, open `ShanShui.xcodeproj`, then Product → Archive.

Test flags (on `build/ShanShui.app/Contents/MacOS/ShanShui`): `--window [--windows N]`, `--seconds N`, `--debug DIR`, `--sweep`.

## Credits

The landscape generator is [shan-shui-inf](https://github.com/LingDong-/shan-shui-inf) by LingDong- (MIT, [license](vendor/shan-shui-inf/LICENSE)), in `vendor/`.

The lock screen plug-in (`LockPlugin/`, not in the store build) is adapted from [Phosphene](https://github.com/kageroumado/phosphene) by kageroumado (MIT, [license](Resources/LICENSE-phosphene)). Build it with `LockPlugin/build.sh` (needs a Developer ID certificate).

## License

MIT. The bundled landscape generator keeps its own MIT license (see Credits).
