import SwiftUI
import AppKit
import ServiceManagement
import Combine
import ApplicationServices

// MARK: - Меню в строке меню

/// Ссылки проекта (поменяй, если переименуешь репозиторий)
enum AppLinks {
    static let github = URL(string: "https://github.com/requiemqqe/RequiemNotch")!
    static let feedback = URL(string: "https://github.com/requiemqqe/RequiemNotch/issues/new")!
}

struct MenuBarContent: View {
    @Environment(\.openSettings) private var openSettings
    @EnvironmentObject private var model: NotchModel
    @EnvironmentObject private var shelf: ShelfModel
    @EnvironmentObject private var clipboard: ClipboardHistory
    @AppStorage("replaceSystemHUD") private var hudEnabled = false

    private var hasUnpinnedClipboard: Bool {
        clipboard.items.contains { !$0.isPinned }
    }

    var body: some View {
        Button(model.isExpanded ? "Close Island" : "Open Island") {
            NotificationCenter.default.post(name: .toggleManualExpand, object: nil)
        }
        .disabled(model.isHiddenHere)

        Button(model.isPaused ? "Resume Island" : "Pause Island") {
            model.isPaused.toggle()
        }

        Divider()

        Button("Clear Shelf (\(shelf.items.count))") {
            withAnimation(NotchAnimation.content) { shelf.clear() }
        }
        .disabled(shelf.items.isEmpty)

        Button("Clear Clipboard History") {
            clipboard.clear()
        }
        .disabled(!hasUnpinnedClipboard)

        if hudEnabled && !AXIsProcessTrusted() {
            Button("HUD: Grant Accessibility Access…") {
                HUDController.requestAccess()
            }
        }

        Divider()

        Button("Settings…") {
            NSApp.activate()          // вывести окно настроек на передний план
            openSettings()
        }
        .keyboardShortcut(",")

        CheckForUpdatesButton()

        Button("Welcome Guide") {
            WelcomeWindow.show()
        }

        Button("Send Feedback…") {
            NSWorkspace.shared.open(AppLinks.feedback)
        }

        Divider()

        Button("Quit RequiemNotch") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

// MARK: - Окно настроек (боковая панель)

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, island, shelf, media, clipboard, devices, hud, about
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general: return "General"
        case .island: return "Island"
        case .shelf: return "Shelf"
        case .media: return "Media"
        case .clipboard: return "Clipboard"
        case .devices: return "Devices & Power"
        case .hud: return "HUD"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .island: return "capsule"
        case .shelf: return "tray.full"
        case .media: return "play.circle"
        case .clipboard: return "doc.on.clipboard"
        case .devices: return "battery.100.bolt"
        case .hud: return "speaker.wave.2"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @State private var selectedTab: SettingsTab = .general

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsTab.allCases, selection: $selectedTab) { tab in
                Label(tab.title, systemImage: tab.symbol)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .frame(width: 195)

            Divider()

            Group {
                switch selectedTab {
                case .general: GeneralSettings()
                case .island: IslandSettings()
                case .shelf: ShelfSettings()
                case .media: MediaSettings()
                case .clipboard: ClipboardSettings()
                case .devices: DevicesAndPowerSettings()
                case .hud: HUDSettings()
                case .about: AboutSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 740, height: 520)
    }
}

// MARK: - Вкладка «General»: язык, автозапуск, обновления, сброс

struct GeneralSettings: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .system
    @EnvironmentObject private var model: NotchModel
    @State private var confirmReset = false
    /// Перезапуск нужен, только если выбран не тот язык, с которым приложение запущено
    private var needsRestart: Bool { language != AppLanguage.atLaunch }

    var body: some View {
        Form {
            Section("Language") {
                Picker(selection: $language) {
                    ForEach(AppLanguage.allCases) { lang in
                        lang.label.tag(lang)
                    }
                } label: {
                    Text("Language")
                    Text("Choose the interface language. The app restarts to apply it.")
                }
                .onChange(of: language) { _, newValue in
                    newValue.apply()
                }

                if needsRestart {
                    HStack {
                        Label("Restart required to apply the language.", systemImage: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart now") { AppLanguage.relaunch() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            Section("Startup") {
                LaunchAtLoginToggle()
            }

            UpdatesSection()

            Section("Reset") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset settings")
                        Text("Restore all preferences to their default values. Files on the shelf are kept.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset All Settings…", role: .destructive) {
                        confirmReset = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .animation(.easeInOut(duration: 0.2), value: needsRestart)
        .alert("Reset all settings?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { resetAllSettings() }
        } message: {
            Text("All preferences will return to their defaults. Your shelf files will not be deleted.")
        }
    }

    private func resetAllSettings() {
        let defaults = UserDefaults.standard
        let preservedKeys = ["lastWelcomeVersion", "hasSeenWelcome", "shelfItems"]
        let preserved = preservedKeys.reduce(into: [String: Any]()) { dict, key in
            if let value = defaults.object(forKey: key) { dict[key] = value }
        }
        if let bundleID = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: bundleID)
        }
        for (key, value) in preserved {
            defaults.set(value, forKey: key)
        }
        model.isPaused = false
        language = .system
    }
}

// MARK: - Вкладка «Island»: поведение, мониторы, вкладки и подгонка

struct IslandSettings: View {
    @AppStorage("openDelay") private var openDelay = 0.12
    @AppStorage("closeDelay") private var closeDelay = 0.30
    @AppStorage("hapticFeedback") private var haptics = true
    @AppStorage("hideInFullscreen") private var hideInFullscreen = false
    @AppStorage("islandScreenMode") private var screenMode: IslandScreenMode = .notch
    @AppStorage("nonNotchMode") private var nonNotchMode: NonNotchMode = .hover
    @AppStorage("showShelfTab") private var showShelfTab = true
    @AppStorage("clipboardHistory") private var clipboardEnabled = true
    @AppStorage("showMirrorButton") private var showMirrorButton = true
    @AppStorage("activityDuration") private var activityDuration = 3.0
    @AppStorage("activityHeightAdjust") private var heightAdjust: Double = 0

    var body: some View {
        Form {
            Section("Behavior") {
                LabeledContent {
                    SliderValue(value: $openDelay, range: 0...0.5, step: 0.02, unit: "s")
                } label: {
                    Text("Open delay")
                    Text("How long to hold the cursor over the notch before the island opens.")
                }

                LabeledContent {
                    SliderValue(value: $closeDelay, range: 0...1, step: 0.05, unit: "s")
                } label: {
                    Text("Close delay")
                    Text("How long the island stays open after the cursor leaves it.")
                }

                Toggle(isOn: $haptics) {
                    Text("Haptic feedback")
                    Text("A light tap on the trackpad when the island opens.")
                }

                Toggle(isOn: $hideInFullscreen) {
                    Text("Hide in full screen")
                    Text("Automatically hide the island when a video or app is in full-screen mode.")
                }
            }

            Section("Displays") {
                Picker(selection: $screenMode) {
                    Text("Notch display").tag(IslandScreenMode.notch)
                    Text("Primary display").tag(IslandScreenMode.main)
                    Text("Follow cursor").tag(IslandScreenMode.cursor)
                } label: {
                    Text("Display")
                    Text("Choose which monitor shows the island when using multiple displays.")
                }

                Picker(selection: $nonNotchMode) {
                    Text("Always show").tag(NonNotchMode.always)
                    Text("Show on hover").tag(NonNotchMode.hover)
                    Text("Hide").tag(NonNotchMode.hidden)
                } label: {
                    Text("Macs without a notch")
                    Text("On a MacBook Air, iMac or external display the island can stay out of the way of the menu bar.")
                }
            }

            Section("Tabs") {
                Toggle(isOn: $showShelfTab) {
                    Text("Shelf")
                    Text("Drop files onto the notch to keep them handy across desktops.")
                }
                .disabled(showShelfTab && !clipboardEnabled && !showMirrorButton)

                Toggle(isOn: $clipboardEnabled) {
                    Text("Clipboard")
                    Text("Show copied text and images in the island.")
                }
                .disabled(clipboardEnabled && !showShelfTab && !showMirrorButton)

                Toggle(isOn: $showMirrorButton) {
                    Text("Mirror")
                    Text("Show a camera button in the island to quickly check how you look before a call.")
                }
                .disabled(showMirrorButton && !showShelfTab && !clipboardEnabled)
            }

            Section("Live notifications") {
                LabeledContent {
                    SliderValue(value: $activityDuration, range: 1.5...6.0, step: 0.5, unit: "s", decimals: 1)
                } label: {
                    Text("Duration")
                    Text("How long charging, track and headphone notifications stay visible.")
                }

                LabeledContent {
                    SliderValue(value: $heightAdjust, range: -6...6, step: 0.5, unit: "pt", signed: true, decimals: 1)
                } label: {
                    Text("Notification height")
                    Text("Fine-tune live notifications so they match the height of your notch exactly.")
                }

                HStack {
                    Spacer()
                    Button("Reset") {
                        activityDuration = 3.0
                        heightAdjust = 0
                    }
                    Button("Preview") {
                        NotificationCenter.default.post(name: .testChargingActivity, object: nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Вкладка «Shelf»: полка файлов

struct ShelfSettings: View {
    @EnvironmentObject private var shelf: ShelfModel
    @AppStorage("showShelfTab") private var showShelfTab = true
    @AppStorage("shelfRemoveOnDragOut") private var removeOnDragOut = false
    @AppStorage("shelfClearOnQuit") private var clearOnQuit = false

    var body: some View {
        Form {
            Section("Behavior") {
                Toggle(isOn: $removeOnDragOut) {
                    Text("Remove after dragging out")
                    Text("Automatically remove a file from the shelf once you drop it into another app or folder.")
                }
                .disabled(!showShelfTab)

                Toggle(isOn: $clearOnQuit) {
                    Text("Clear shelf on quit")
                    Text("Start with an empty shelf each time RequiemNotch launches.")
                }
                .disabled(!showShelfTab)
            }

            Section("Storage") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Files on shelf: \(shelf.items.count)")
                        Text("Only links to the original files are stored; files are never copied or moved.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Shelf", role: .destructive) {
                        withAnimation(NotchAnimation.content) { shelf.clear() }
                    }
                    .disabled(shelf.items.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Вкладка «Media»: плеер

struct MediaSettings: View {
    @AppStorage("showMusicActivity") private var showActivity = true
    @AppStorage("musicActivityOnChangeOnly") private var onChangeOnly = false
    @AppStorage("ignoreBrowserMedia") private var ignoreBrowsers = false
    @AppStorage("showSkipButtons") private var showSkipButtons = false
    @AppStorage("playPauseAnimation") private var playPauseAnimation = 0.15
    @AppStorage("progressHoverAnimation") private var hoverAnimation = 0.12
    @AppStorage("artworkColors") private var artworkColors = true

    var body: some View {
        Form {
            Section("Notifications") {
                Toggle(isOn: $showActivity) {
                    Text("Show track changes")
                    Text("Briefly show the artwork when a new track starts or playback resumes.")
                }

                Toggle(isOn: $onChangeOnly) {
                    Text("Only when track changes")
                    Text("Do not show the notification again when resuming the same track from pause.")
                }
                .disabled(!showActivity)

                HStack {
                    Spacer()
                    Button("Preview") {
                        NotificationCenter.default.post(name: .testMusicActivity, object: nil)
                    }
                }
            }

            Section("Sources") {
                Toggle(isOn: $ignoreBrowsers) {
                    Text("Ignore browser media")
                    Text("Do not show videos or audio playing in Safari, Chrome, Arc and other web browsers.")
                }
            }

            Section("Player") {
                Toggle(isOn: $showSkipButtons) {
                    Text("Show 15-second skip buttons")
                    Text("Useful for podcasts, audiobooks and videos.")
                }
            }

            Section("Appearance") {
                Toggle(isOn: $artworkColors) {
                    Text("Colors from artwork")
                    Text("Tint the equalizer, progress bar and buttons with the main color of the current artwork. When off, everything stays white.")
                }
            }

            Section("Animations") {
                LabeledContent {
                    SliderValue(value: $playPauseAnimation, range: 0...0.5, step: 0.05, unit: "s")
                } label: {
                    Text("Play/Pause icon")
                    Text("How quickly the play and pause icons switch. 0 turns the animation off.")
                }
                LabeledContent {
                    SliderValue(value: $hoverAnimation, range: 0...0.5, step: 0.02, unit: "s")
                } label: {
                    Text("Progress bar on hover")
                    Text("How quickly the progress bar thickens when you hover over it. 0 turns the animation off.")
                }
            }

            Section {
                Label("Works with Music, Spotify, browsers (YouTube) and most players that appear in Control Center.",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Вкладка «Clipboard»: история буфера обмена

struct ClipboardSettings: View {
    @EnvironmentObject private var clipboard: ClipboardHistory
    @AppStorage("clipboardHistory") private var enabled = true
    @AppStorage("clipboardSaveImages") private var saveImages = true
    @AppStorage("clipboardLimit") private var limit = 30
    @AppStorage("clipboardAutoPaste") private var autoPaste = false
    @State private var trusted = AXIsProcessTrusted()
    @State private var confirmClearAll = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Clipboard history") {
                Toggle(isOn: $enabled) {
                    Text("Keep clipboard history")
                    Text("Remember the text and images you copy, so you can copy them again from the island.")
                }
                Toggle(isOn: $saveImages) {
                    Text("Save copied images")
                    Text("Keep screenshots and copied pictures in the history.")
                }
                .disabled(!enabled)

                Picker(selection: $limit) {
                    ForEach([10, 30, 50, 100], id: \.self) { Text(verbatim: "\($0)").tag($0) }
                } label: {
                    Text("Items to keep")
                    Text("Pinned items are kept regardless of this limit.")
                }
                .disabled(!enabled)
            }

            Section("Pasting") {
                Toggle(isOn: $autoPaste) {
                    Text("Paste automatically on click")
                    Text("Send ⌘V to the active app right after you click an item in the history.")
                }
                .disabled(!enabled)

                if enabled && autoPaste && !trusted {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Accessibility access required", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("RequiemNotch needs it to send the paste shortcut to the active app.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Grant Access") { HUDController.requestAccess() }
                    }
                }
            }

            Section("Storage") {
                HStack {
                    Text("Saved items: \(clipboard.items.count)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Folder") { clipboard.revealFolderInFinder() }
                    Button("Clear History") { clipboard.clear() }
                        .disabled(!clipboard.items.contains { !$0.isPinned })
                    Button("Clear All…", role: .destructive) { confirmClearAll = true }
                        .disabled(clipboard.items.isEmpty)
                }
            }

            Section {
                Label("Passwords copied from password managers are never saved. History is stored only on this Mac.",
                      systemImage: "lock.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in trusted = AXIsProcessTrusted() }
        .alert("Clear all clipboard items?", isPresented: $confirmClearAll) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) { clipboard.clearAll() }
        } message: {
            Text("This will delete all saved items, including pinned ones.")
        }
    }
}

// MARK: - Вкладка «Devices & Power»: батарея и Bluetooth

struct DevicesAndPowerSettings: View {
    @AppStorage("showChargingActivity") private var showCharging = true
    @AppStorage("colorfulBattery") private var colorful = false
    @AppStorage("showBluetoothActivity") private var showBluetooth = true
    @AppStorage("bluetoothHeadphonesOnly") private var headphonesOnly = true

    var body: some View {
        Form {
            Section("Battery") {
                Toggle(isOn: $showCharging) {
                    Text("Show charging animation")
                    Text("Show the battery level for a few seconds when you connect the charger.")
                }
                Toggle(isOn: $colorful) {
                    Text("Colorful battery")
                    Text("Green when the charge is high, then yellow, orange and red as it drops. When off, the icon looks like the one in the macOS menu bar.")
                }
                HStack {
                    Spacer()
                    Button("Preview") {
                        NotificationCenter.default.post(name: .testChargingActivity, object: nil)
                    }
                }
            }

            Section("Bluetooth") {
                Toggle(isOn: $showBluetooth) {
                    Text("Show connected devices")
                    Text("Show the device icon and battery level when headphones connect.")
                }
                Toggle(isOn: $headphonesOnly) {
                    Text("Headphones only")
                    Text("When off, keyboards, mice and other Bluetooth devices are shown too.")
                }
                .disabled(!showBluetooth)

                HStack {
                    Spacer()
                    Button("Preview") {
                        NotificationCenter.default.post(name: .testBluetoothActivity, object: nil)
                    }
                }
            }

            Section {
                Label("Battery level is available for AirPods and Beats. Other headphones are shown without it.",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Вкладка «HUD»: громкость и яркость

struct HUDSettings: View {
    @AppStorage("replaceSystemHUD") private var enabled = false
    @AppStorage("replaceVolumeHUD") private var replaceVolume = true
    @AppStorage("replaceBrightnessHUD") private var replaceBrightness = true
    @AppStorage("hudShowPercent") private var showPercent = true
    @State private var trusted = AXIsProcessTrusted()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var needsPermission: Bool {
        enabled && (replaceVolume || replaceBrightness)
    }

    var body: some View {
        Form {
            Section("Volume and brightness") {
                Toggle(isOn: $enabled) {
                    Text("Replace system HUD")
                    Text("Show volume and brightness changes in the island instead of the standard macOS indicator.")
                }
                Toggle(isOn: $replaceVolume) {
                    Text("Volume")
                    Text("Show volume changes in the island.")
                }
                .disabled(!enabled)

                Toggle(isOn: $replaceBrightness) {
                    Text("Brightness")
                    Text("Show built-in display brightness changes in the island.")
                }
                .disabled(!enabled)

                Toggle(isOn: $showPercent) {
                    Text("Show percentage")
                    Text("Show the exact level next to the bar.")
                }
                .disabled(!needsPermission)

                HStack {
                    Spacer()
                    Button("Preview") {
                        NotificationCenter.default.post(name: .testHUDActivity, object: nil)
                    }
                }
            }

            if needsPermission {
                Section("Permission") {
                    if trusted {
                        Label("Accessibility access granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Accessibility access required", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("RequiemNotch needs it to catch the volume and brightness keys before macOS shows its own indicator.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("Grant Access") { HUDController.requestAccess() }
                        }
                    }
                }
            }

            Section {
                Label("Hold Option and Shift while pressing the keys for finer steps. Brightness works on the built-in display.",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in trusted = AXIsProcessTrusted() }
    }
}

// MARK: - Вкладка «About»

struct AboutSettings: View {
    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text(verbatim: "RequiemNotch")
                .font(.title.bold())
            Text("A Dynamic Island for your Mac.")
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text("Version")
                Text(verbatim: version)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                Link(destination: AppLinks.github) {
                    Label("View on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: AppLinks.feedback) {
                    Label("Send Feedback", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
            .padding(.top, 6)

            Text("Made by requiem")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

// MARK: - Ползунок со значением

struct SliderValue: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    var signed = false
    var decimals = 2

    var body: some View {
        HStack {
            Slider(value: $value, in: range, step: step)
                .frame(width: 160)
            let fmt = signed ? "%+.\(decimals)f %@" : "%.\(decimals)f %@"
            Text(verbatim: String(format: fmt, value, unit))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)
        }
    }
}

// MARK: - Язык приложения

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, ru, uk

    var id: String { rawValue }

    /// Язык, с которым приложение запущено (запоминается один раз при старте)
    static let atLaunch: AppLanguage =
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .system

    /// Названия языков пишем на самих языках — так их узнают в любом интерфейсе
    @ViewBuilder var label: some View {
        switch self {
        case .system: Text("System default")
        case .en: Text(verbatim: "English")
        case .ru: Text(verbatim: "Русский")
        case .uk: Text(verbatim: "Українська")
        }
    }

    /// Сохранить выбор: macOS применит его при следующем запуске
    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
    }

    /// Перезапустить приложение
    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

// MARK: - Автозапуск при входе в систему

struct LaunchAtLoginToggle: View {
    @State private var status = SMAppService.mainApp.status
    @State private var enabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $enabled) {
                Text("Launch at login")
                Text("Start RequiemNotch automatically when you log in to your Mac.")
            }
            .onChange(of: enabled) { _, newValue in
                do {
                    if newValue {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                } catch {
                    print("Launch at login: \(error)")
                }
                status = SMAppService.mainApp.status
                enabled = status == .enabled
            }

            if status == .requiresApproval {
                HStack {
                    Label("Approval required in System Settings → Login Items.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Login Items") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .onAppear {
            status = SMAppService.mainApp.status
            enabled = status == .enabled
        }
    }
}
