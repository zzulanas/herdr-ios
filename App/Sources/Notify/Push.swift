import SwiftUI
import UserNotifications
import HerdrKit

/// Push notifications. The box sends them (herdr-notify, a small script the
/// app installs there): iOS closes our SSH connection in the background, so
/// only the box can see an agent start waiting. This side asks permission,
/// gets the device token, hands it to the box over the open connection, and
/// opens the agent when a notification is tapped.
@MainActor @Observable
final class Push {
    static let shared = Push()

    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var token: String?
    private var registrations = PushRegistrations(UserDefaults.standard.dictionary(forKey: "push.registered") as? [String: String] ?? [:])
    /// What versions before `registrations` kept: machine id -> token. Emptied as machines connect.
    @ObservationIgnored private var uploadedBefore = UserDefaults.standard.dictionary(forKey: "push.uploaded") as? [String: String] ?? [:]
    /// The box's file was read, or written, on this connection.
    @ObservationIgnored private var checked = false

    /// One stable id per install names this phone's file on the box.
    let deviceID: String = {
        if let id = UserDefaults.standard.string(forKey: "push.deviceID") { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: "push.deviceID")
        return id
    }()

    /// "sandbox" for development-signed builds, else "production" (from the
    /// embedded provisioning profile's aps-environment).
    let environment: String = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let start = raw.range(of: Data("<?xml".utf8)), let end = raw.range(of: Data("</plist>".utf8)),
              let plist = try? PropertyListSerialization.propertyList(from: raw[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any]
        else { return "sandbox" }   // simulator / no profile
        return (ent["aps-environment"] as? String) == "production" ? "production" : "sandbox"
    }()

    /// The signing team, to prefill the APNs setup.
    let teamID: String? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let start = raw.range(of: Data("<?xml".utf8)), let end = raw.range(of: Data("</plist>".utf8)),
              let plist = try? PropertyListSerialization.propertyList(from: raw[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return (plist["TeamIdentifier"] as? [String])?.first
    }()

    func refreshAuthorization() async {
        #if DEBUG
        // HERDR_DEBUG_SLOW_PERMISSION: seconds iOS takes to say whether notifications are allowed.
        if let t = ProcessInfo.processInfo.environment["HERDR_DEBUG_SLOW_PERMISSION"].flatMap(Double.init) { try? await Task.sleep(for: .seconds(t)) }
        #endif
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Ask once (after the first good connection), then register for a token.
    func requestIfNeeded() async {
        await refreshAuthorization()
        if authorization == .notDetermined {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorization()
        }
        if authorization == .authorized || authorization == .provisional || authorization == .ephemeral {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func didRegister(_ deviceToken: Data) {
        token = deviceToken.map { String(format: "%02x", $0) }.joined()
    }

    /// Makes sure the box has this phone's token (~/.config/herdr-ios/devices/<id>.json). The file is
    /// looked at once per connection: the box may have been set up anew, or have dropped the token.
    /// `force` writes it anyway.
    func upload(to store: AppStore, force: Bool = false) async {
        guard let token, store.phase == .connected, let machine = store.activeMachine,
              let core = store.hello?.coreID, !core.isEmpty else { return }
        if !force {
            if checked, registrations.has(token, on: core) { return }
            let r = try? await store.exec(argv: ["sh", "-c", #"cat "$HOME/.config/herdr-ios/devices/$1.json" 2>/dev/null || :"#, "sh", deviceID],
                                          cwd: nil, on: nil, timeout: 10, input: nil)
            guard store.phase == .connected, store.hello?.coreID == core else { return }
            if let r, r.code == 0, !r.timedOut {
                if PushRegistrations.token(inFile: r.stdout) == token { record(token, on: core, at: machine); return }
                registrations.forget(core)
            } else if registrations.has(token, on: core) {
                return      // couldn't look; the next connection does
            }
        }
        let body: [String: Any] = ["token": token, "env": environment, "name": UIDevice.current.name,
                                   "bundle": Bundle.main.bundleIdentifier ?? "", "updated": Int(Date().timeIntervalSince1970)]
        guard let json = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys]) else { return }
        // If the reply gets lost the token may be there all the same, and removing the machine must say so.
        let hadOne = registrations.hasAny(on: core)
        registrations.mayHave(on: core); save()
        let r = try? await store.exec(argv: ["sh", "-c", #"mkdir -p "$HOME/.config/herdr-ios/devices" && cat > "$HOME/.config/herdr-ios/devices/$1.json""#, "sh", deviceID],
                                      cwd: nil, on: nil, timeout: 15, input: json)
        if let r, !r.timedOut {
            if r.code != 0 { if !hadOne { registrations.forget(core); save() } }
            else if store.hello?.coreID == core { record(token, on: core, at: machine) }
        }
    }

    /// Takes this phone off a box.
    var removeCommand: [String] { ["sh", "-c", #"rm -f "$HOME/.config/herdr-ios/devices/$1.json""#, "sh", deviceID] }

    /// The connection ended: look at the box's file again on the next one.
    func linkEnded() { checked = false }

    private func record(_ token: String, on core: String, at machine: MachineConfig) {
        checked = true
        registrations.record(token, on: core)
        uploadedBefore[machine.id.uuidString] = nil
        save()
    }

    func registered(on machine: MachineConfig?) -> Bool {
        guard let core = machine?.coreID, let token else { return false }
        return registrations.has(token, on: core)
    }

    /// Its box has a token of this phone, as far as we know.
    func mayBeRegistered(on machine: MachineConfig) -> Bool {
        machine.lastCore.map { registrations.hasAny(on: $0) } == true || uploadedBefore[machine.id.uuidString] != nil
    }

    func leftBehind(by machine: MachineConfig, now core: String, machines: [MachineConfig]) -> String? {
        registrations.leftBehind(by: machine, now: core, machines: machines)
    }
    func forget(core: String) { registrations.forget(core); save() }

    /// The machine was removed. `box`: no other saved machine is the same one.
    func forget(_ machine: MachineConfig, box: Bool) {
        checked = false
        if box, let core = machine.lastCore { registrations.forget(core) }
        uploadedBefore[machine.id.uuidString] = nil
        save()
    }

    private func save() {
        if AppStore.isDemoMode { return }
        UserDefaults.standard.set(registrations.tokens, forKey: "push.registered")
        UserDefaults.standard.set(uploadedBefore, forKey: "push.uploaded")
    }

    #if DEBUG
    func demoRegister(on core: String) { registrations.record("demo", on: core) }
    #endif
}

/// Registers for pushes and routes taps to the agent or review they're about.
final class HerdrAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static weak var store: AppStore? { didSet { deliver() } }
    /// A tap that launched the app can come before there is a store.
    @MainActor private static var tapped: PendingOpen?
    @MainActor private static func deliver() {
        guard let store, let tap = tapped else { return }
        tapped = nil
        store.open(tap)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        #if DEBUG
        // HERDR_DEBUG_TAP: a push payload's "herdr" part, as if tapping it had launched the app.
        Self.tapped = ProcessInfo.processInfo.environment["HERDR_DEBUG_TAP"].flatMap(PendingOpen.init(debug:))
        #endif
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in
            Push.shared.didRegister(deviceToken)
            if let store = Self.store { await Push.shared.upload(to: store) }
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("push registration failed: \(error)")
    }

    /// In the app, the store's own toasts already say it: no system banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let tap = PendingOpen(push: response.notification.request.content.userInfo) else { return }
        await MainActor.run {
            Self.tapped = tap
            Self.deliver()
        }
    }
}
