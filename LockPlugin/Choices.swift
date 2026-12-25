// Adapted from Phosphene, https://github.com/kageroumado/phosphene, MIT License, Copyright (c) 2026 kageroumado
//
// The one choice that the extension offers in System Settings (a tile with a name and a picture).
// The host wants its own private Swift types. We encode look-alikes (same names of the fields), archive them,
// and let the unarchiver read them back as the private class. Encode only: nothing is ever decoded.

import Foundation

struct Key: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// An enum case without values is {"name": {}}.
struct Case: Encodable {
    let name: String
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Key.self)
        _ = c.nestedContainer(keyedBy: Key.self, forKey: Key(name))
    }
}

// The thumbnail case .image(url:).
struct Image: Encodable {
    let url: URL
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Key.self)
        var n = c.nestedContainer(keyedBy: Key.self, forKey: Key("image"))
        try n.encode(url, forKey: Key("url"))
    }
}

struct Id: Encodable { var id: String }
struct MenuItem: Encodable { var id: Id, localizedTitle: String, isDestructive: Bool }
struct ContextMenu: Encodable { var items: [MenuItem] }

struct ChoiceID: Encodable {
    struct Descriptor: Encodable { var provider: String, identifier: String, files: [URL], configuration: Data }
    var id: String
    var descriptor: Descriptor
}

struct ChoiceDescriptor: Encodable {
    var id: ChoiceID
    var provider: String, identifier: String, name: String, localizedDescription: String
    var thumbnail: Image
    var isDownloaded: Bool
    var options: [Int]  // none (the picker controls are not modeled)
}

struct SettingsItem: Encodable {
    var id: ChoiceID
    var localizedName: String
    var thumbnail: Image
    var choice: ChoiceDescriptor
    var contentBadge: Case
    var showInTopLevel: Bool
    var sortOrder: Int
    var disposability: Case
    var contextMenu: ContextMenu
}

struct SettingsGroup: Encodable {
    var id: Id
    var items: [SettingsItem]
    var localizedName: String
    var disposability: Case
    var sortOrder: Int
    var sortID: Id
    var shouldHideItemLabels: Bool
    var contextMenu: ContextMenu
}

struct SettingsViewModel: Encodable {
    var groups: [SettingsGroup]
    var refreshPolicy: Case
    var isModificationDisabled: Bool
}

struct SettingsViewModels: Encodable {
    var desktop: SettingsViewModel
    var screenSaver: SettingsViewModel
}

// The archive carries the key of the private class.
@objc(ShimViewModelsXPC)
final class ShimViewModelsXPC: NSObject, NSSecureCoding {
    static let supportsSecureCoding = true
    let value: SettingsViewModels
    init(value: SettingsViewModels) { self.value = value }
    required init?(coder: NSCoder) { fatalError("encode only") }
    func encode(with coder: NSCoder) {
        do { try (coder as? NSKeyedArchiver)?.encodeEncodable(value, forKey: "WallpaperSettingsViewModels") } catch {
            NSLog("ShanShui wallpaper: settings encode failed: %@", "\(error)")
        }
    }
}

// The group of one tile, for the desktop and for the screen saver. nil if the private class is missing.
func makeSettingsViewModels() -> AnyObject? {
    let bundleID = Bundle.main.bundleIdentifier ?? "com.samuapps.shanshui.lockplugin.wallpaper"
    let picture = Bundle.main.url(forResource: "background-4k", withExtension: "jpg") ?? URL(fileURLWithPath: "/")
    let id = ChoiceID(id: "shanshui", descriptor: .init(provider: bundleID, identifier: "shanshui", files: [], configuration: Data("shanshui".utf8)))
    let item = SettingsItem(
        id: id, localizedName: "Shan Shui Lock Screen", thumbnail: Image(url: picture),
        choice: ChoiceDescriptor(id: id, provider: bundleID, identifier: "shanshui", name: "Shan Shui Lock Screen",
                                 localizedDescription: "Shows the landscape of the Shan Shui app on the lock screen", thumbnail: Image(url: picture),
                                 isDownloaded: true, options: []),
        contentBadge: Case(name: "none"), showInTopLevel: true, sortOrder: 0,
        disposability: Case(name: "none"),
        contextMenu: ContextMenu(items: []))
    let model = SettingsViewModel(
        groups: [SettingsGroup(id: Id(id: "shan-shui"), items: [item], localizedName: "Shan Shui Animated Wallpaper",
                               disposability: Case(name: "none"), sortOrder: -100, sortID: Id(id: "com.apple.wallpaper.aerials"),
                               shouldHideItemLabels: false, contextMenu: ContextMenu(items: []))],
        refreshPolicy: Case(name: "default"), isModificationDisabled: false)

    // Not secure coding: the archive is read back as the private class, which secure coding forbids. The archive never
    // leaves this function (made here, read here), so there is no foreign input.
    guard let realClass = objc_getClass("WallpaperSettingsViewModelsXPC") as? AnyClass,
          let data = try? NSKeyedArchiver.archivedData(
            withRootObject: ShimViewModelsXPC(value: SettingsViewModels(desktop: model, screenSaver: model)), requiringSecureCoding: false),
          let reader = try? NSKeyedUnarchiver(forReadingFrom: data)
    else { return nil }
    reader.requiresSecureCoding = false
    reader.decodingFailurePolicy = .setErrorAndReturn
    reader.setClass(realClass, forClassName: "ShimViewModelsXPC")
    defer { reader.finishDecoding() }
    return reader.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as AnyObject?
}
