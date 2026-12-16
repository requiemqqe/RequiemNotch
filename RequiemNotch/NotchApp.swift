import SwiftUI
import AppKit
import Combine

// MARK: - Точка входа

@main
struct NotchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // Иконка в строке меню
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(appDelegate.controller.model)
                .environmentObject(appDelegate.controller.shelf)
                .environmentObject(appDelegate.controller.clipboard)
                .environmentObject(appDelegate.controller.hud)
        } label: {
            Image(nsImage: MenuBarIcon.image)
        }
        // Окно настроек
        Settings {
            SettingsView()
                .environmentObject(appDelegate.controller.model)
                .environmentObject(appDelegate.controller.shelf)
                .environmentObject(appDelegate.controller.clipboard)
                .environmentObject(appDelegate.controller.hud)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = NotchWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Без иконки в Dock и без пункта меню (как у NotchNook)
        NSApp.setActivationPolicy(.accessory)
        // Запомнить язык запуска — по нему настройки решают, нужен ли перезапуск
        _ = AppLanguage.atLaunch

        controller.show()

        // Первый запуск — объяснить, как всё работает
        WelcomeWindow.showIfNeeded()

        // Запустить проверку обновлений
        _ = Updater.shared

        // Подключили/отключили монитор, сменили разрешение — пересчитать позицию
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.controller.reposition() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if UserDefaults.standard.bool(forKey: "shelfClearOnQuit") {
            controller.shelf.clear()
        }
    }
}

// MARK: - Модель состояния

/// Поведение острова на Mac без выреза
enum NonNotchMode: String, CaseIterable, Identifiable {
    case always, hover, hidden
    var id: String { rawValue }

    static var current: NonNotchMode {
        NonNotchMode(rawValue: UserDefaults.standard.string(forKey: "nonNotchMode") ?? "") ?? .hover
    }
}

/// На каком экране показывать остров
enum IslandScreenMode: String, CaseIterable, Identifiable {
    case notch, main, cursor
    var id: String { rawValue }

    static var current: IslandScreenMode {
        IslandScreenMode(rawValue: UserDefaults.standard.string(forKey: "islandScreenMode") ?? "") ?? .notch
    }
}

/// Что показано справа в раскрытом острове
enum RightPanel: String, CaseIterable {
    case shelf, clipboard, mirror
}

/// Мини-уведомления, которые остров показывает сам (без наведения)
enum NotchActivity: Equatable {
    case charging
    case nowPlaying
    case bluetooth
    case hud
}

final class NotchModel: ObservableObject {
    @Published var isExpanded = false
    /// Над островом сейчас тащат файл
    @Published var isDropTargeted = false
    /// Что показано справа: полка, буфер обмена или зеркало
    @Published var rightPanel: RightPanel = .shelf
    /// Сколько файлов на полке (от этого зависит высота острова)
    @Published var shelfCount = 0
    /// У текущего экрана есть вырез
    @Published var hasNotch = true
    /// Остров временно поставлен на паузу из строки меню
    @Published var isPaused = UserDefaults.standard.bool(forKey: "isIslandPaused") {
        didSet { UserDefaults.standard.set(isPaused, forKey: "isIslandPaused") }
    }
    /// Остров скрыт из-за полноэкранного приложения
    @Published var isFullscreenHidden = false

    /// Остров скрыт полностью (пауза, полноэкранный режим или выключен на Mac без выреза)
    var isHiddenHere: Bool {
        isPaused || isFullscreenHidden || (!hasNotch && NonNotchMode.current == .hidden)
    }
    /// Текущее мини-уведомление (nil — ничего не показываем)
    @Published var activity: NotchActivity? = nil
    /// Уведомление сейчас видно. Отдельно от activity: при закрытии содержимое
    /// остаётся внутри, пока остров сужается, и убирается только в конце анимации
    @Published var activityVisible = false
    /// Реальный размер выреза (или запасной, если экран без выреза)
    @Published var notchSize = CGSize(width: 200, height: 32)
    /// Высота правой панели
    var panelHeight: CGFloat {
        switch rightPanel {
        case .shelf: return ShelfLayout.height(for: shelfCount)
        case .clipboard, .mirror: return 186
        }
    }
    /// Размер раскрытого острова: растёт вместе с правой панелью
    var expandedSize: CGSize {
        CGSize(width: 640, height: 70 + panelHeight)
    }
    /// Размер острова с мини-уведомлением: вырез + по 80pt с каждой стороны
    /// (HUD громкости и яркости шире — по 130pt, чтобы влезла полоска)
    var activitySize: CGSize {
        let extra: CGFloat = activity == .hud ? 260 : 160
        return CGSize(width: notchSize.width + extra, height: notchSize.height)
    }
}

// MARK: - Размер выреза

extension NSScreen {
    /// nil, если у экрана нет выреза (внешний монитор, старые маки)
    var notchSize: CGSize? {
        guard safeAreaInsets.top > 0,
              let left = auxiliaryTopLeftArea?.width,
              let right = auxiliaryTopRightArea?.width else { return nil }
        return CGSize(width: frame.width - left - right, height: safeAreaInsets.top)
    }
}

// MARK: - Панель поверх меню-бара

final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        // Выше строки меню, чтобы перекрывать область выреза
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        backgroundColor = .clear
        isOpaque = false
        // Тёмное оформление для системных элементов внутри острова
        appearance = NSAppearance(named: .darkAqua)
        hasShadow = false
        isMovable = false
        acceptsMouseMovedEvents = true
        // Виден на всех рабочих столах и поверх полноэкранных приложений
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    // Остров НИКОГДА не забирает клавиатуру. Раньше после клика по острову он становился
    // «ключевым окном» и перехватывал ⌘C / ⌘V и набор текста — вставка в другие
    // приложения переставала работать, пока не кликнешь обратно в документ.
    // Кнопки, ползунки, перетаскивание и меню работают и без этого
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Контроллер: позиция + наведение мыши

final class NotchWindowController {
    let model = NotchModel()
    let battery = BatteryMonitor()
    let shelf = ShelfModel()
    let nowPlaying = NowPlayingMonitor()
    let bluetooth = BluetoothMonitor()
    let hud = HUDController()
    private lazy var panel = NotchPanel()
    private weak var currentScreen: NSScreen?
    private var activityHideWork: DispatchWorkItem?
    private var dragPollTimer: Timer?
    private var fullscreenTimer: Timer?
    private var manuallyOpened = false
    private var monitors: [Any] = []
    /// Панель большая и прозрачная; видимая часть рисуется в SwiftUI
    /// (высота с запасом под полку из трёх рядов и тень)
    private let panelSize = CGSize(width: 760, height: 400)
    let clipboard = ClipboardHistory()
    private var subscriptions = Set<AnyCancellable>()

    func show() {
        panel.contentView = NSHostingView(rootView: NotchView()
            .environmentObject(model)
            .environmentObject(battery)
            .environmentObject(shelf)
            .environmentObject(nowPlaying)
            .environmentObject(bluetooth)
            .environmentObject(hud)
            .environmentObject(clipboard)
            // Остров всегда чёрный — рисуем его в тёмной теме, даже если в macOS
            // включена светлая (иначе серые иконки становятся тёмными и не видны)
            .environment(\.colorScheme, .dark))

        // Камера работает, только пока остров раскрыт и выбрана вкладка зеркала
        model.$isExpanded
            .combineLatest(model.$rightPanel)
            .map { expanded, panel in expanded && panel == .mirror }
            .removeDuplicates()
            .sink { active in CameraController.shared.setActive(active) }
            .store(in: &subscriptions)

        // Высота острова следит за количеством файлов на полке
        shelf.$items
            .sink { [weak self] items in self?.model.shelfCount = items.count }
            .store(in: &subscriptions)
        shelf.isCursorOutsideIsland = { [weak self] in
            guard let self else { return false }
            let mouse = NSEvent.mouseLocation
            let f = self.panel.frame
            let size = self.model.expandedSize
            let hot = NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height,
                             width: size.width, height: size.height + 10)
            return !hot.contains(mouse)
        }

        clipboard.start()

        // Громкость или яркость изменились — показать HUD
        hud.onShow = { [weak self] in
            self?.showActivity(.hud, duration: 1.5)
        }
        hud.start()

        // Подключили наушники — показать мини-уведомление
        bluetooth.onConnected = { [weak self] in
            guard Self.setting("showBluetoothActivity", default: true) else { return }
            self?.showActivity(.bluetooth, duration: 4)
        }
        bluetooth.start()

        // Новый трек или старт воспроизведения — показать мини-уведомление
        nowPlaying.onTrackChanged = { [weak self] in
            guard Self.setting("showMusicActivity", default: true) else { return }
            self?.showActivity(.nowPlaying)
        }
        nowPlaying.start()

        // Подключили зарядку — показать мини-уведомление
        battery.onPluggedIn = { [weak self] in
            guard Self.setting("showChargingActivity", default: true) else { return }
            self?.showActivity(.charging)
        }
        // Кнопки «Preview» из настроек и действие из строки меню
        let nc = NotificationCenter.default
        nc.addObserver(forName: .testChargingActivity, object: nil, queue: .main) { [weak self] _ in
            self?.showActivity(.charging)
        }
        nc.addObserver(forName: .testMusicActivity, object: nil, queue: .main) { [weak self] _ in
            self?.showActivity(.nowPlaying)
        }
        nc.addObserver(forName: .testBluetoothActivity, object: nil, queue: .main) { [weak self] _ in
            self?.showActivity(.bluetooth)
        }
        nc.addObserver(forName: .testHUDActivity, object: nil, queue: .main) { [weak self] _ in
            self?.hud.preview()
        }
        nc.addObserver(forName: .toggleManualExpand, object: nil, queue: .main) { [weak self] _ in
            self?.toggleManualExpand()
        }
        nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reposition()
            self?.syncFullscreenMonitoring()
        }

        let wsNC = NSWorkspace.shared.notificationCenter
        wsNC.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateFullscreenState()
        }
        wsNC.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateFullscreenState()
        }
        syncFullscreenMonitoring()

        reposition()
        panel.ignoresMouseEvents = true   // прозрачная часть не должна мешать кликам
        panel.orderFrontRegardless()

        let handler: (NSEvent) -> Void = { [weak self] event in
            switch event.type {
            case .leftMouseDown:
                self?.handleMouseDownOutsideIfNeeded()
                self?.startDragPollingIfNeeded()
            case .leftMouseDragged:
                self?.startDragPollingIfNeeded()
            case .leftMouseUp:
                self?.stopDragPolling()
            default:
                break
            }
            self?.updateHover()
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { e in
            handler(e); return e
        }) {
            monitors.append(l)
        }
    }

    private func targetScreen() -> NSScreen? {
        switch IslandScreenMode.current {
        case .notch:
            return NSScreen.screens.first(where: { $0.notchSize != nil }) ?? NSScreen.main ?? NSScreen.screens.first
        case .main:
            return NSScreen.main ?? NSScreen.screens.first
        case .cursor:
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        }
    }

    func reposition() {
        guard let screen = targetScreen() else { return }
        currentScreen = screen
        // Mac без выреза: «псевдовырез» высотой со строку меню
        let menuBarHeight = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        model.notchSize = screen.notchSize ?? CGSize(width: 180, height: menuBarHeight)
        model.hasNotch = screen.notchSize != nil
        let f = screen.frame
        panel.setFrame(NSRect(x: f.midX - panelSize.width / 2,
                              y: f.maxY - panelSize.height,
                              width: panelSize.width,
                              height: panelSize.height),
                       display: true)
        updateFullscreenState()
    }

    private func toggleManualExpand() {
        guard !model.isHiddenHere else { return }
        if model.isExpanded {
            manuallyOpened = false
            setExpanded(false)
        } else {
            manuallyOpened = true
            setExpanded(true)
        }
    }

    private func handleMouseDownOutsideIfNeeded() {
        guard manuallyOpened, model.isExpanded else { return }
        let mouse = NSEvent.mouseLocation
        let f = panel.frame
        let size = model.expandedSize
        let hot = NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height,
                         width: size.width, height: size.height + 10)
        if !hot.contains(mouse) {
            manuallyOpened = false
            setExpanded(false)
        }
    }

    // MARK: Полноэкранный режим

    private func syncFullscreenMonitoring() {
        if Self.setting("hideInFullscreen", default: false) {
            if fullscreenTimer == nil {
                let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.updateFullscreenState()
                }
                timer.tolerance = 0.3
                fullscreenTimer = timer
            }
            updateFullscreenState()
        } else {
            fullscreenTimer?.invalidate()
            fullscreenTimer = nil
            if model.isFullscreenHidden { model.isFullscreenHidden = false }
        }
    }

    private func updateFullscreenState() {
        guard Self.setting("hideInFullscreen", default: false),
              let screen = currentScreen ?? targetScreen() else {
            if model.isFullscreenHidden { model.isFullscreenHidden = false }
            return
        }
        let fullscreen = Self.hasFullscreenWindow(on: screen)
        guard fullscreen != model.isFullscreenHidden else { return }
        model.isFullscreenHidden = fullscreen
        if fullscreen {
            manuallyOpened = false
            if model.isExpanded { setExpanded(false) }
            if model.activity != nil { hideActivity(animated: false) }
        }
    }

    private static func hasFullscreenWindow(on screen: NSScreen) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let screenRect = CGRect(
            x: screen.frame.minX,
            y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ignoredOwners: Set<String> = ["Dock", "Window Server", "NotificationCenter", "Control Center"]

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            if let owner = info[kCGWindowOwnerName as String] as? String, ignoredOwners.contains(owner) {
                continue
            }
            if abs(bounds.minX - screenRect.minX) <= 2,
               abs(bounds.minY - screenRect.minY) <= 2,
               abs(bounds.width - screenRect.width) <= 2,
               abs(bounds.height - screenRect.height) <= 2 {
                return true
            }
        }
        return false
    }

    private var activityDuration: Double {
        let value = UserDefaults.standard.double(forKey: "activityDuration")
        return value > 0 ? value : 3.0
    }

    /// Показать мини-уведомление на несколько секунд
    func showActivity(_ activity: NotchActivity, duration: Double? = nil) {
        guard !model.isExpanded else { return }   // остров раскрыт — не мешаем
        guard !model.isHiddenHere else { return } // остров скрыт / на паузе
        let stayDuration = duration ?? (activity == .hud ? 1.5 : activityDuration)
        activityHideWork?.cancel()

        if model.activityVisible {
            // Уже что-то показано — меняем содержимое на месте
            withAnimation(NotchAnimation.activityIn) { model.activity = activity }
        } else {
            // Сначала вставляем невидимое содержимое, на следующем кадре раскрываем остров —
            // так иконки выезжают вместе с краями, а не появляются рывком
            model.activity = activity
            DispatchQueue.main.async { [weak self] in
                withAnimation(NotchAnimation.activityIn) { self?.model.activityVisible = true }
            }
        }

        let work = DispatchWorkItem { [weak self] in self?.hideActivity() }
        activityHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + stayDuration, execute: work)
    }

    /// Плавно скрыть уведомление: остров сужается, иконки съезжают к центру и растворяются
    private func hideActivity(animated: Bool = true) {
        activityHideWork?.cancel()
        guard animated else {
            model.activityVisible = false
            model.activity = nil
            return
        }
        withAnimation(NotchAnimation.activityOut) { model.activityVisible = false }
        // Содержимое убираем только когда анимация закончилась
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.model.activityVisible else { return }
            self.model.activity = nil
        }
    }

    // MARK: Наведение мыши

    // Отложенное раскрытие/сворачивание (защита от дёрганья)
    private var hoverWork: DispatchWorkItem?
    private var pendingTarget: Bool?

    // Задержки берутся из настроек (SettingsView), по умолчанию 0.12 и 0.3 сек
    private var openDelay: Double {
        UserDefaults.standard.object(forKey: "openDelay") as? Double ?? 0.12
    }
    private var closeDelay: Double {
        UserDefaults.standard.object(forKey: "closeDelay") as? Double ?? 0.30
    }

    private func startDragPollingIfNeeded() {
        guard dragPollTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            guard let self else { return }
            if NSEvent.pressedMouseButtons & 1 == 0 {
                self.stopDragPolling()
                self.updateHover()
                return
            }
            self.updateHover()
        }
        timer.tolerance = 0.02
        dragPollTimer = timer
    }

    private func stopDragPolling() {
        dragPollTimer?.invalidate()
        dragPollTimer = nil
    }

    private func isDraggingExternalFile() -> Bool {
        guard !shelf.isDraggingOut else { return false }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return false }
        let dragPasteboard = NSPasteboard(name: .drag)
        guard dragPasteboard.types?.contains(.fileURL) == true else { return false }
        return dragPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }

    private func updateHover() {
        // Остров скрыт (пауза, полноэкранный режим или выключен на Mac без выреза)
        if model.isHiddenHere {
            manuallyOpened = false
            if model.isExpanded { setExpanded(false) }
            return
        }

        // Режим следования за курсором: переносим панель при смене экрана
        if IslandScreenMode.current == .cursor && !model.isExpanded {
            let mouse = NSEvent.mouseLocation
            if let hoveredScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }),
               hoveredScreen !== currentScreen {
                reposition()
            }
        }

        let draggingFile = isDraggingExternalFile()
        let mouse = NSEvent.mouseLocation
        let f = panel.frame
        // Зона срабатывания: чуть больше выреза в свёрнутом виде (и шире, когда несут файл),
        // весь остров — в раскрытом
        let collapsedPadX: CGFloat = draggingFile ? 60 : 20
        let collapsedPadY: CGFloat = draggingFile ? 16 : 6
        let size = model.isExpanded
            ? model.expandedSize
            : CGSize(width: model.notchSize.width + collapsedPadX,
                     height: model.notchSize.height + collapsedPadY)
        // +10 сверху: у самого края экрана y курсора == верхней границе,
        // а NSRect.contains верхнюю границу не включает — отсюда были «прыжки»
        let hot = NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height,
                         width: size.width, height: size.height + 10)
        let inside = hot.contains(mouse)

        // Если открыли через строку меню — ждём, пока курсор сам зайдёт в остров, и не закрываем до этого
        if manuallyOpened && model.isExpanded {
            if inside { manuallyOpened = false }
            cancelPending()
            return
        }

        // Тащат внешний файл на свёрнутый вырез — раскрываем мгновенно на вкладку полки,
        // чтобы drop не потерялся даже при быстром движении
        if !model.isExpanded && inside && draggingFile && Self.setting("showShelfTab", default: true) {
            cancelPending()
            if model.rightPanel != .shelf {
                withAnimation(NotchAnimation.content) { model.rightPanel = .shelf }
            }
            setExpanded(true)
            return
        }

        // Пока над раскрытым островом держат файл — не сворачиваем
        if !inside && model.isExpanded && model.isDropTargeted {
            cancelPending()
            return
        }

        // Курсор там, где и должен быть — отменяем запланированное переключение
        guard inside != model.isExpanded else {
            cancelPending()
            return
        }
        // Такое переключение уже запланировано — ждём
        if pendingTarget == inside { return }

        cancelPending()
        pendingTarget = inside
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingTarget = nil
            // Пока зажата кнопка мыши (тащим файл) — не сворачиваем,
            // иначе перетаскивание с полки оборвётся. Свернёмся после отпускания.
            if !inside && (NSEvent.pressedMouseButtons & 1 != 0 || self.model.isDropTargeted) { return }
            self.setExpanded(inside)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? openDelay : closeDelay), execute: work)
    }

    private func cancelPending() {
        hoverWork?.cancel()
        hoverWork = nil
        pendingTarget = nil
    }

    private static func firstEnabledPanel() -> RightPanel {
        if setting("showShelfTab", default: true) { return .shelf }
        if setting("clipboardHistory", default: true) { return .clipboard }
        if setting("showMirrorButton", default: true) { return .mirror }
        return .shelf
    }

    private func setExpanded(_ value: Bool) {
        // Вкладку выключили в настройках, пока она была выбрана — переключиться на доступную
        if value {
            switch model.rightPanel {
            case .shelf where !Self.setting("showShelfTab", default: true),
                 .clipboard where !Self.setting("clipboardHistory", default: true),
                 .mirror where !Self.setting("showMirrorButton", default: true):
                model.rightPanel = Self.firstEnabledPanel()
            default:
                break
            }
        }
        // Остров раскрывают поверх уведомления — убираем его сразу,
        // чтобы после сворачивания не всплыло устаревшее
        if value && model.activity != nil { hideActivity(animated: false) }
        withAnimation(value ? NotchAnimation.open : NotchAnimation.close) {
            model.isExpanded = value
        }
        panel.ignoresMouseEvents = !value
        // Свернулись — зеркало выключаем (камера гаснет)
        if !value {
            manuallyOpened = false
            if model.rightPanel == .mirror { model.rightPanel = Self.firstEnabledPanel() }
        }

        // Лёгкий щелчок трекпада при раскрытии
        if value && Self.setting("hapticFeedback", default: true) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    /// Прочитать переключатель из настроек
    private static func setting(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }
}

extension Notification.Name {
    static let testMusicActivity = Notification.Name("RequiemNotch.testMusicActivity")
    static let testBluetoothActivity = Notification.Name("RequiemNotch.testBluetoothActivity")
    static let testHUDActivity = Notification.Name("RequiemNotch.testHUDActivity")
    static let toggleManualExpand = Notification.Name("RequiemNotch.toggleManualExpand")
}
