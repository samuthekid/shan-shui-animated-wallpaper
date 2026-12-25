// Adapted from Phosphene, https://github.com/kageroumado/phosphene, MIT License, Copyright (c) 2026 kageroumado
// (the entry point, the XPC interface, the remote context, the snapshot wrapper, the caller check)
//
// The lock screen plug-in: a system wallpaper extension. WallpaperAgent asks this process for a view of a screen (acquire).
// We make a context that the window server shows, put a LockScene into its root layer, and give the context id back.
// Private API (WallpaperExtensionKit, remote CAContext). Never in the store build.

import AppKit
import ExtensionFoundation
import IOSurface
import os
import Security

let log = Logger(subsystem: "com.samuapps.shanshui.lockplugin.wallpaper", category: "host")

@main
final class ShanShuiExtension: NSObject, AppExtension {
    override required init() {
        super.init()
        // The private framework brings the XPC classes of the host. It stays loaded.
        if dlopen("/System/Library/PrivateFrameworks/WallpaperExtensionKit.framework/WallpaperExtensionKit", RTLD_LAZY) != nil {
            patchSnapshotEncode()
        } else {
            NSLog("ShanShui wallpaper: WallpaperExtensionKit did not load")
        }
    }

    var configuration: some AppExtensionConfiguration { WallpaperExtensionConfig() }
}

// MARK: connection

struct WallpaperExtensionConfig: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        guard isAppleCaller(connection) else { return false }
        let exported = NSXPCInterface(with: (any WallpaperExtensionXPCProtocol).self)
        // The classes that may travel in the messages: the private ones of the host (found by name) and the plain ones.
        let names = ["WallpaperIDXPC", "WallpaperCreationRequestXPC", "WallpaperUpdateRequestXPC", "WallpaperRemoteContextXPC",
                     "WallpaperSnapshotXPC", "WallpaperContentTypeSetXPC", "WallpaperChoiceIDXPC", "WallpaperChoiceIDsXPC",
                     "WallpaperExtensionChoiceRequestXPC", "WallpaperChoiceRequestAdditionResultXPC", "WallpaperDebugRequestXPC",
                     "WallpaperDebugResponseXPC", "WallpaperMigrationVersionXPC", "WallpaperSettingsViewModelsXPC", "AuditTokenXPC"]
        let types = NSMutableSet()
        for name in names { if let c = objc_getClass(name) { types.add(c) } }
        [NSString.self, NSNumber.self, NSData.self, NSArray.self, NSDictionary.self, NSURL.self, NSError.self].forEach { types.add($0) }
        let classes = types as! Set<AnyHashable>

        typealias H = WallpaperXPCHandler
        // (selector, argument index, is it in the reply)
        let selectors: [(Selector, Int, Bool)] = [
            (#selector(H.acquire(withId:request:reply:)), 0, false), (#selector(H.acquire(withId:request:reply:)), 1, false),
            (#selector(H.acquire(withId:request:reply:)), 0, true),
            (#selector(H.update(withId:request:reply:)), 0, false), (#selector(H.update(withId:request:reply:)), 1, false),
            (#selector(H.invalidate(withId:reply:)), 0, false),
            (#selector(H.snapshot(withId:reply:)), 0, false), (#selector(H.snapshot(withId:reply:)), 0, true),
            (#selector(H.provideSettingsViewModels(withContentTypes:reply:)), 0, false),
            (#selector(H.provideSettingsViewModels(withContentTypes:reply:)), 0, true),
            (#selector(H.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 0, false),
            (#selector(H.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 1, false),
            (#selector(H.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 0, true),
            (#selector(H.removeChoiceRequest(withChoiceRequest:reply:)), 0, false),
            (#selector(H.selectedChoicesDidChange(for:reply:)), 0, false),
            (#selector(H.invokeContextMenuAction(withMenuItemID:groupItemID:reply:)), 0, false),
            (#selector(H.invokeContextMenuAction(withMenuItemID:groupItemID:reply:)), 1, false),
            (#selector(H.isChoiceDownloaded(with:reply:)), 0, false),
            (#selector(H.download(withChoiceID:reply:)), 0, false),
            (#selector(H.pauseDownload(for:reply:)), 0, false), (#selector(H.cancelDownload(for:reply:)), 0, false),
            (#selector(H.resumeDownload(for:reply:)), 0, false), (#selector(H.removeDownload(for:reply:)), 0, false),
            (#selector(H.migrateSelectedChoice(for:reply:)), 0, false), (#selector(H.migrateSelectedChoice(for:reply:)), 0, true),
            (#selector(H.migrate(from:to:reply:)), 0, false), (#selector(H.migrate(from:to:reply:)), 1, false),
            (#selector(H.skipShuffledContent(withId:reply:)), 0, false), (#selector(H.canSkipShuffledContent(withId:reply:)), 0, false),
            (#selector(H.handleDebugRequest(for:reply:)), 0, false), (#selector(H.handleDebugRequest(for:reply:)), 0, true),
            (#selector(H.handleNotification(withNamed:reply:)), 0, false),
        ]
        for (sel, index, isReply) in selectors { exported.setClasses(classes, for: sel, argumentIndex: index, ofReply: isReply) }
        connection.exportedInterface = exported
        connection.remoteObjectInterface = NSXPCInterface(with: (any WallpaperExtensionProxyXPCProtocol).self)
        connection.exportedObject = WallpaperXPCHandler()
        onMain { Hosting.connection = connection }
        connection.resume()
        // The host keeps the last view models on disk and does not ask again: push the current ones (menu, picture).
        onMain { Hosting.pushSettings() }
        return true
    }
}

// Only Apple's own processes (WallpaperAgent, System Settings) may talk to the extension. The peer is found by its audit
// token, never by its pid. If the token cannot be read (an OS that dropped the private property), the caller is accepted:
// the extension then works as before, instead of never starting.
func isAppleCaller(_ connection: NSXPCConnection) -> Bool {
    guard connection.responds(to: NSSelectorFromString("auditToken")) else { return true }
    var token = connection.auditToken
    let attrs = [kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }] as CFDictionary
    var code: SecCode?
    var req: SecRequirement?
    guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess, let req
    else { return true }
    let ok = SecCodeCheckValidity(code, [], req) == errSecSuccess
    if !ok { NSLog("ShanShui wallpaper: rejected a caller that is not from Apple") }
    return ok
}

// MARK: the host calls

final class WallpaperXPCHandler: NSObject, WallpaperExtensionXPCProtocol {
    func acquire(withId id: Any?, request: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        // The size comes in the request: destination.{size, scaleFactor, directDisplayID}. Found by name (Mirror), as the types are private.
        var size = CGSize(width: 2560, height: 1440), scale: CGFloat = 2
        var display: UInt32?
        if let dest = request.flatMap({ find("destination", in: $0) }) {
            for p in Mirror(reflecting: dest).children {
                if p.label == "size", let v = p.value as? CGSize { size = v }
                if p.label == "scaleFactor", let v = p.value as? CGFloat { scale = v }
                if p.label == "directDisplayID", let v = p.value as? UInt32 { display = v }
            }
        }
        let preview = (request.flatMap { find("isPreview", in: $0) } as? Bool) ?? false
        let uuid = wallpaperUUID(id)
        log.notice("acquire \(uuid) \(Int(size.width))x\(Int(size.height)) @\(scale) display \(display ?? 0) preview \(preview)")
        onMain {
            Hosting.acquire(uuid, size: size, scale: scale, display: display, preview: preview) { obj in
                reply(obj, obj == nil ? NSError(domain: "ShanShuiWallpaper", code: 1) : nil)
            }
        }
    }

    // The host says if the surface is shown (activityState). A surface that is not shown pauses: no pan, no generation.
    func update(withId id: Any?, request: Any?, reply: @escaping ((any Error)?) -> Void) {
        let suspended = request.flatMap { find("activityState", in: $0) }.map { caseName($0).contains("suspended") } ?? false
        let uuid = wallpaperUUID(id)
        log.notice("update \(uuid) suspended \(suspended) \(request.map { String(describing: $0) }?.prefix(300) ?? "")")
        onMain { Hosting.surfaces[uuid]?.scene.suspended = suspended }
        reply(nil)
    }

    // The surface goes after a grace time, unless it is acquired again (the host asks again soon after many events).
    func invalidate(withId id: Any?, reply: @escaping ((any Error)?) -> Void) {
        let uuid = wallpaperUUID(id)
        log.notice("invalidate \(uuid)")
        onMain { Hosting.invalidate(uuid) }
        reply(nil)
    }

    func snapshot(withId id: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        let uuid = wallpaperUUID(id)
        onMain { reply(Hosting.snapshot(uuid), nil) }
    }

    func provideSettingsViewModels(withContentTypes _: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        log.notice("provideSettingsViewModels")
        reply(makeSettingsViewModels(), nil)
    }

    // Nothing else is offered: no downloads, no choices to add or remove, no shuffle, no settings. The replies are empty.
    func addChoiceRequest(withChoiceRequest _: Any?, onBehalfOfProcess _: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func removeChoiceRequest(withChoiceRequest _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func selectedChoicesDidChange(for _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }

    func invokeContextMenuAction(withMenuItemID _: Any?, groupItemID _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func isChoiceDownloaded(with _: Any?, reply: @escaping (NSNumber?, (any Error)?) -> Void) { reply(NSNumber(value: true), nil) }
    func download(withChoiceID _: Any?, reply: ((any Error)?) -> Void) -> Any? { reply(nil); return nil }
    func pauseDownload(for _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func cancelDownload(for _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func resumeDownload(for _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func removeDownload(for _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func migrateSelectedChoice(for _: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func migrate(from _: Any?, to _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func skipShuffledContent(withId _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func canSkipShuffledContent(withId _: Any?, reply: @escaping (Bool, (any Error)?) -> Void) { reply(false, nil) }
    func handleDebugRequest(for _: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func handleNotification(withNamed _: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
}

func onMain(_ f: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(f) }
}

// The first value with this label in the value and below it (a few levels).
func find(_ label: String, in value: Any, depth: Int = 0) -> Any? {
    guard depth < 6 else { return nil }
    for child in Mirror(reflecting: value).children {
        if child.label == label { return child.value }
        if let found = find(label, in: child.value, depth: depth + 1) { return found }
    }
    return nil
}

// `.suspended(reason)` is "suspended", `.active` is "active".
func caseName(_ value: Any) -> String {
    let m = Mirror(reflecting: value)
    return m.displayStyle == .enum ? (m.children.first?.label ?? String(describing: value)) : String(describing: value)
}

// The id of a surface (a Space, the lock screen, a preview): the first UUID in the private id value.
func wallpaperUUID(_ value: Any?, depth: Int = 0) -> UUID {
    func search(_ v: Any, _ depth: Int) -> UUID? {
        if let u = v as? UUID { return u }
        guard depth < 8 else { return nil }
        for c in Mirror(reflecting: v).children { if let u = search(c.value, depth + 1) { return u } }
        return nil
    }
    return value.flatMap { search($0, 0) } ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
}

// MARK: surfaces

// One surface that the host shows: the context, its root layer, the landscape in it.
@MainActor
final class Hosted {
    let ctx: CAContext, root: CALayer, preview: Bool
    var scene: LockScene, size: CGSize, scale: CGFloat
    var teardown: DispatchWorkItem?
    init(ctx: CAContext, root: CALayer, scene: LockScene, size: CGSize, scale: CGFloat, preview: Bool) {
        self.ctx = ctx; self.root = root; self.scene = scene; self.size = size; self.scale = scale; self.preview = preview
    }
}

@MainActor
enum Hosting {
    static var surfaces: [UUID: Hosted] = [:]  // by the id of the host. A new acquire of the same id reuses the context.
    static var connection: NSXPCConnection?  // the host, to push the menu again
    static let graceSeconds = 5.0
    static let listening: Void = LockLink.on("state") {
        surfaces.values.forEach { $0.scene.refresh() }
        // Without a surface that shows it there is no answer: the app then uses a photo.
        if surfaces.values.contains(where: { !$0.preview && $0.scene.shown }) { LockLink.post("shown") }
    }

    static func acquire(_ uuid: UUID, size: CGSize, scale: CGFloat, display: UInt32?, preview: Bool, reply: @escaping (AnyObject?) -> Void) {
        _ = listening
        let h: Hosted
        if let old = surfaces[uuid] {
            h = old
            h.teardown?.cancel()
            h.teardown = nil
            if h.size != size || h.scale != scale {  // the screen changed: a new landscape in the same root
                h.scene.stop()
                h.root.frame = CGRect(origin: .zero, size: size)
                h.scene = LockScene(root: h.root, screen: display, preview: preview)
                h.size = size
                h.scale = scale
            }
        } else {
            // An id for a display goes in the options. Without one, the plain remote context.
            let raw: Any? = display.map { CAContext.perform(NSSelectorFromString("remoteContextWithOptions:"), with: ["displayId": $0])?.takeUnretainedValue() }
                ?? CAContext.remoteContext()
            guard let ctx = raw as? CAContext, ctx.contextId != 0 else { return reply(nil) }
            let root = CALayer()
            root.frame = CGRect(origin: .zero, size: size)
            root.contentsScale = scale
            ctx.layer = root
            h = Hosted(ctx: ctx, root: root, scene: LockScene(root: root, screen: display, preview: preview), size: size, scale: scale, preview: preview)
            surfaces[uuid] = h
        }
        log.notice("live: \(surfaces.count)")
        CATransaction.flush()
        guard let obj = remoteContextXPC(contextId: h.ctx.contextId) else { return reply(nil) }
        reply(obj)
    }

    static func pushSettings() {
        log.notice("push settings")
        (connection?.remoteObjectProxy as? any WallpaperExtensionProxyXPCProtocol)?.updateSettingsViewModels(makeSettingsViewModels()) { _ in }
    }

    static func invalidate(_ uuid: UUID) {
        guard let h = surfaces[uuid] else { return }
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                h.scene.stop()
                h.ctx.layer = nil
                surfaces[uuid] = nil
            }
        }
        h.teardown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + graceSeconds, execute: work)
    }

    // A still for the host: the landscape, or the bundled picture before the first lock.
    static func snapshot(_ uuid: UUID) -> AnyObject? {
        let image = (surfaces[uuid] ?? surfaces.values.first)?.scene.picture() ?? Bundle.main.url(forResource: "landscape", withExtension: "jpg")
            .flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        guard let image, let s = makeSurface(w: image.width, h: image.height) else { return nil }
        s.lock(options: [], seed: nil)
        CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                  space: sRGB, bitmapInfo: K.bitmapInfo)?.draw(image, in: CGRect(x: 0, y: 0, width: s.width, height: s.height))
        s.unlock(options: [], seed: nil)
        return snapshotXPC(surface: s)
    }
}

// MARK: private value classes of the host
// Both are Swift classes with one stored value. They are made without an initializer and the value is written into the
// instance. The offset comes from the ivar; the checks keep a changed layout from corrupting memory.

func remoteContextXPC(contextId: UInt32) -> AnyObject? {
    guard let cls = objc_getClass("WallpaperRemoteContextXPC") as? AnyClass, let raw = class_createInstance(cls, 0) else { return nil }
    let offset = class_getInstanceVariable(cls, "box").map(ivar_getOffset) ?? 8
    guard offset >= 0, offset + MemoryLayout<UInt32>.size <= class_getInstanceSize(cls) else { return nil }
    Unmanaged.passUnretained(raw as AnyObject).toOpaque().advanced(by: offset).storeBytes(of: contextId, as: UInt32.self)
    return raw as AnyObject
}

func snapshotOffset(_ cls: AnyClass) -> Int { class_getInstanceVariable(cls, "rawValue").map(ivar_getOffset) ?? 8 }

func snapshotXPC(surface: IOSurface) -> AnyObject? {
    guard let cls = objc_getClass("WallpaperSnapshotXPC") as? AnyClass, let raw = class_createInstance(cls, 0),
          snapshotOffset(cls) + MemoryLayout<UnsafeRawPointer>.size <= class_getInstanceSize(cls) else { return nil }
    Unmanaged.passUnretained(raw as AnyObject).toOpaque().advanced(by: snapshotOffset(cls))
        .storeBytes(of: UnsafeRawPointer(Unmanaged.passRetained(surface).toOpaque()), as: UnsafeRawPointer.self)
    return raw as AnyObject
}

// The system encode of a snapshot does not always put the surface into the message (the host then drops the snapshot).
// So the encode writes the "surface" itself. If anything is missing, the system encode runs as before.
func patchSnapshotEncode() {
    let sel = NSSelectorFromString("encodeWithCoder:")
    guard let cls = objc_getClass("WallpaperSnapshotXPC") as? AnyClass, let method = class_getInstanceMethod(cls, sel),
          let xpcCoder = NSClassFromString("NSXPCCoder") else { return }
    typealias Encode = @convention(c) (AnyObject, Selector, NSCoder) -> Void
    typealias EncodeXPC = @convention(c) (AnyObject, Selector, xpc_object_t, NSString) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Encode.self)
    let encodeXPC = NSSelectorFromString("encodeXPCObject:forKey:")
    let offset = snapshotOffset(cls)
    let block: @convention(block) (AnyObject, NSCoder) -> Void = { obj, coder in
        let p = Unmanaged.passUnretained(obj).toOpaque().load(fromByteOffset: offset, as: UnsafeRawPointer?.self)
        guard coder.isKind(of: xpcCoder), let p, let imp = class_getMethodImplementation(object_getClass(coder), encodeXPC) else {
            return original(obj, sel, coder)
        }
        let surface = Unmanaged<IOSurface>.fromOpaque(p).takeUnretainedValue()
        unsafeBitCast(imp, to: EncodeXPC.self)(coder, encodeXPC, IOSurfaceCreateXPCObject(surface), "surface")
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
}
