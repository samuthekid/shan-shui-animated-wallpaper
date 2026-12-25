import AppKit

// The Direct app is only the container of the wallpaper extension (WallpaperExtension/). Speed and density are chosen in
// System Settings > Wallpaper, in the "..." menu of the Shan Shui tile. So on launch it opens that pane and quits.
// The credits and licenses (shan-shui-inf, Phosphene) are in Contents/Resources (LICENSE-*).
NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!,
                        configuration: NSWorkspace.OpenConfiguration()) { _, _ in exit(0) }
RunLoop.main.run()
