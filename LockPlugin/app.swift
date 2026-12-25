import SwiftUI

// The app around the lock screen plug-in. It only explains the setup: macOS finds the plug-in when this app was opened once.
let storeID = "com.samuapps.shanshui"

struct Guide: View {
    @State private var installed = Self.hasApp()
    static func hasApp() -> Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: storeID) != nil }
    func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Shan Shui on your lock screen").font(.title2.bold())
            Text("This plug-in shows the moving landscape of the Shan Shui app while your Mac is locked. It needs the app: the plug-in does not draw anything by itself.")
            step(1, "Get the Shan Shui app", installed ? "Installed." : "Not found on this Mac. The plug-in does not work without it.") {
                if !installed { Button("Open the Mac App Store") { open("https://apps.apple.com/app/shan-shui-animated-wallpaper/id6824972219") } }
            }
            step(2, "Turn it on in the app", "Open Shan Shui. In its 山水 menu, turn on Show on Lock Screen. Keep the app running.") { EmptyView() }
            step(3, "Choose the wallpaper", "In System Settings > Wallpaper, choose Shan Shui Lock Screen and turn on Show on all Spaces. Then lock your Mac to see it.") {
                Button("Open Wallpaper Settings") { open("x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") }
            }
            Divider()
            Text("**To go back:** choose another wallpaper in System Settings > Wallpaper.\n**To uninstall:** choose another wallpaper first, then move this app to the Trash.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(28).frame(width: 480)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in installed = Self.hasApp() }
    }

    func step(_ n: Int, _ title: String, _ text: String, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "\(n).circle.fill").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text)
                action()
            }
        }
    }
}

@main struct LockPluginApp: App {
    var body: some Scene {
        Window("Shan Shui Lock Screen", id: "guide") { Guide() }.windowResizability(.contentSize)
    }
}
