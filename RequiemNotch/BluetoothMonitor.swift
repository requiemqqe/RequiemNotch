import SwiftUI
import AppKit
import Combine
import IOBluetooth

// MARK: - Подключённое Bluetooth-устройство

struct BluetoothAccessory: Equatable {
    let address: String
    let name: String
    let symbol: String
    let isAudio: Bool
    var left: Int?
    var right: Int?
    var single: Int?
    var caseLevel: Int?

    /// Заряд для показа: общий, либо минимальный из двух наушников
    var level: Int? { single ?? [left, right].compactMap { $0 }.min() }

    /// Подробная подсказка при наведении на значок
    var batterySummary: String {
        var parts: [String] = []
        if let left, let right {
            parts.append("L: \(left)% · R: \(right)%")
        } else if let left {
            parts.append("L: \(left)%")
        } else if let right {
            parts.append("R: \(right)%")
        } else if let single {
            parts.append("\(single)%")
        }
        if let caseLevel {
            parts.append("Case: \(caseLevel)%")
        }
        return parts.isEmpty ? name : "\(name) (\(parts.joined(separator: " · ")))"
    }
}

// MARK: - Слежение за подключением наушников и других устройств

final class BluetoothMonitor: NSObject, ObservableObject {
    /// Все отслеживаемые подключённые устройства (отсортированы по актуальности)
    @Published private(set) var devices: [BluetoothAccessory] = []
    /// Устройство, которое только что подключилось (для компактного уведомления)
    @Published private(set) var latestConnected: BluetoothAccessory?

    /// Основное устройство для показа в шапке острова (приоритет у аудиоустройств)
    var current: BluetoothAccessory? {
        devices.first(where: \.isAudio) ?? devices.first
    }

    /// Вызывается, когда подключили устройство
    var onConnected: (() -> Void)?

    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var defaultsObserver: NSObjectProtocol?
    private var lastHeadphonesOnly = UserDefaults.standard.object(forKey: "bluetoothHeadphonesOnly") as? Bool ?? true
    /// Первые секунды после запуска macOS сообщает об уже подключённых устройствах —
    /// их запоминаем, но уведомление не показываем
    private var isStarting = true
    /// Обновление заряда раз в минуту, пока устройство подключено
    private var refreshTimer: Timer?
    /// Сколько раз подряд по таймеру заряд не удалось узнать
    private var emptyRefreshes = 0

    func start() {
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:))
        )
        syncConnectedDevices(notify: false)

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let currentSetting = UserDefaults.standard.object(forKey: "bluetoothHeadphonesOnly") as? Bool ?? true
            guard currentSetting != self.lastHeadphonesOnly else { return }
            self.lastHeadphonesOnly = currentSetting
            self.syncConnectedDevices(notify: false)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.isStarting = false
        }
    }

    private func syncConnectedDevices(notify: Bool) {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let connected = paired.filter { $0.isConnected() && shouldShow($0) }
        let allowedAddresses = Set(connected.compactMap(\.addressString))

        // Убираем устройства, которые больше не подходят под фильтр или отключились
        devices.removeAll { !allowedAddresses.contains($0.address) }
        if let latest = latestConnected, !allowedAddresses.contains(latest.address) {
            latestConnected = current
        }

        for device in connected {
            registerConnected(device, notify: notify)
        }
        ensureBatteryPolling()
    }

    @objc private func deviceConnected(_ notification: IOBluetoothUserNotification,
                                       device: IOBluetoothDevice) {
        registerConnected(device, notify: !isStarting)
    }

    private func registerConnected(_ device: IOBluetoothDevice, notify: Bool) {
        guard shouldShow(device), let address = device.addressString else { return }

        // Следим за отключением этого устройства
        disconnectNotifications[address]?.unregister()
        disconnectNotifications[address] = device.register(
            forDisconnectNotification: self,
            selector: #selector(deviceDisconnected(_:device:))
        )

        let name = device.name ?? "Bluetooth"
        let audio = Self.isAudioDevice(device, name: name)
        let existing = devices.first(where: { $0.address == address })
        let accessory = BluetoothAccessory(
            address: address,
            name: name,
            symbol: Self.symbol(for: device, name: name),
            isAudio: audio,
            left: existing?.left,
            right: existing?.right,
            single: existing?.single,
            caseLevel: existing?.caseLevel
        )

        devices.removeAll { $0.address == address }
        devices.insert(accessory, at: 0)
        latestConnected = accessory

        if notify { onConnected?() }

        // Заряд приходит не сразу после подключения — спрашиваем несколько раз
        emptyRefreshes = 0
        for delay in [1.0, 4.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshBattery(fromTimer: false)
            }
        }
        ensureBatteryPolling()
    }

    private func ensureBatteryPolling() {
        guard !devices.isEmpty else {
            refreshTimer?.invalidate()
            refreshTimer = nil
            return
        }
        if refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                self?.refreshBattery(fromTimer: true)
            }
        }
    }

    @objc private func deviceDisconnected(_ notification: IOBluetoothUserNotification,
                                          device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        notification.unregister()
        disconnectNotifications[address] = nil
        withAnimation(NotchAnimation.content) {
            devices.removeAll { $0.address == address }
            if latestConnected?.address == address {
                latestConnected = current
            }
        }
        if devices.isEmpty {
            refreshTimer?.invalidate()
            refreshTimer = nil
        }
    }

    // MARK: Заряд

    /// Берём заряд из системного отчёта Bluetooth — там же, откуда его показывает
    /// сама macOS в меню Bluetooth. Работает с любыми наушниками, которые сообщают заряд системе
    private func refreshBattery(fromTimer: Bool) {
        let tracked = devices
        guard !tracked.isEmpty else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let report = Self.readSystemReport(for: tracked)
            DispatchQueue.main.async {
                guard let self else { return }
                var anyLevels = false
                var updatedList = self.devices

                for index in updatedList.indices {
                    let dev = updatedList[index]
                    guard let levels = report[dev.address],
                          levels.main != nil || levels.left != nil || levels.right != nil else { continue }
                    anyLevels = true
                    updatedList[index].single = levels.main
                    updatedList[index].left = levels.left
                    updatedList[index].right = levels.right
                    updatedList[index].caseLevel = levels.caseLevel
                }

                if anyLevels {
                    self.emptyRefreshes = 0
                    if updatedList != self.devices {
                        withAnimation(NotchAnimation.content) {
                            self.devices = updatedList
                            if let latest = self.latestConnected,
                               let updatedLatest = updatedList.first(where: { $0.address == latest.address }) {
                                self.latestConnected = updatedLatest
                            }
                        }
                    }
                } else if fromTimer {
                    // Устройства не сообщают заряд системе — после 5 минутных проверок останавливаем таймер
                    self.emptyRefreshes += 1
                    if self.emptyRefreshes >= 5 {
                        self.refreshTimer?.invalidate()
                        self.refreshTimer = nil
                    }
                }
            }
        }
    }

    private struct Levels {
        var main: Int?, left: Int?, right: Int?, caseLevel: Int?
    }

    /// Запускает `system_profiler SPBluetoothDataType -json` один раз и собирает заряд для всех отслеживаемых устройств
    private static func readSystemReport(for devices: [BluetoothAccessory]) -> [String: Levels] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = json["SPBluetoothDataType"] as? [[String: Any]] else { return [:] }

        var results: [String: Levels] = [:]
        // Адрес в отчёте записан как AA:BB:CC…, а в IOBluetooth — как aa-bb-cc…
        let targets = devices.map { device in
            (accessory: device, wanted: device.address.uppercased().replacingOccurrences(of: "-", with: ":"))
        }

        for controller in controllers {
            guard let connected = controller["device_connected"] as? [[String: Any]] else { continue }
            for entry in connected {
                for (deviceName, value) in entry {
                    guard let info = value as? [String: Any] else { continue }
                    let deviceAddress = (info["device_address"] as? String)?.uppercased()
                    guard let match = targets.first(where: {
                        deviceAddress == $0.wanted || deviceName == $0.accessory.name
                    }) else { continue }

                    results[match.accessory.address] = Levels(
                        main: percent(info["device_batteryLevelMain"]),
                        left: percent(info["device_batteryLevelLeft"]),
                        right: percent(info["device_batteryLevelRight"]),
                        caseLevel: percent(info["device_batteryLevelCase"])
                    )
                }
            }
        }
        return results
    }

    /// "85%" → 85
    private static func percent(_ value: Any?) -> Int? {
        guard let text = value as? String,
              let number = Int(text.filter(\.isNumber)),
              number >= 0, number <= 100 else { return nil }
        return number
    }

    // MARK: Что показывать

    private func shouldShow(_ device: IOBluetoothDevice) -> Bool {
        let headphonesOnly = UserDefaults.standard.object(forKey: "bluetoothHeadphonesOnly") as? Bool ?? true
        guard headphonesOnly else { return true }
        return Self.isAudioDevice(device, name: device.name ?? "")
    }

    private static func isAudioDevice(_ device: IOBluetoothDevice, name: String) -> Bool {
        let n = name.lowercased()
        // 0x04 — класс «аудиоустройства» (наушники, колонки)
        return device.deviceClassMajor == 0x04
            || n.contains("airpods") || n.contains("beats") || n.contains("buds")
            || n.contains("headphone") || n.contains("headset")
    }

    /// Иконка по названию и типу устройства
    private static func symbol(for device: IOBluetoothDevice, name: String) -> String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        if n.contains("buds") { return "earbuds" }
        if n.contains("mouse") { return "magicmouse" }
        if n.contains("keyboard") { return "keyboard" }
        if n.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if n.contains("speaker") || n.contains("jbl") { return "hifispeaker" }
        if device.deviceClassMajor == 0x04 { return "headphones" }
        return "wave.3.right"
    }
}

// MARK: - Иконка устройства с кольцом заряда вокруг

struct DeviceBatteryRing: View {
    let symbol: String
    let level: Int?
    var size: CGFloat = 22
    var lineWidth: CGFloat = 2.2

    private var color: Color {
        guard let level else { return .white }
        return level <= 20 ? .red : .green
    }

    var body: some View {
        ZStack {
            // Фон кольца
            Circle()
                .stroke(.white.opacity(0.2), lineWidth: lineWidth)
            // Заполненная часть = заряд
            if let level {
                Circle()
                    .trim(from: 0, to: CGFloat(level) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.6), value: level)
            }
            Image(systemName: symbol)
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Мини-уведомление: слева иконка с кольцом, справа процент

struct BluetoothCompactView: View {
    @EnvironmentObject var bluetooth: BluetoothMonitor

    private var device: BluetoothAccessory? { bluetooth.latestConnected ?? bluetooth.current }

    var body: some View {
        HStack {
            DeviceBatteryRing(symbol: device?.symbol ?? "headphones",
                              level: device?.level,
                              size: 22)
                .symbolEffect(.bounce, value: device?.address)
            Spacer()
            if let level = device?.level {
                Text("\(level)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(level <= 20 ? Color.red : Color.green)
                    .contentTransition(.numericText())
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .animation(NotchAnimation.content, value: device?.level)
    }
}

// MARK: - Значок устройства в шапке раскрытого острова

struct BluetoothBadge: View {
    @EnvironmentObject var bluetooth: BluetoothMonitor

    private var tooltip: String {
        bluetooth.devices.map(\.batterySummary).joined(separator: "\n")
    }

    var body: some View {
        if let device = bluetooth.current {
            HStack(spacing: 5) {
                DeviceBatteryRing(symbol: device.symbol, level: device.level,
                                  size: 18, lineWidth: 1.8)
                if let level = device.level {
                    Text("\(level)%")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .help(tooltip)
            .transition(.blurFade)
        }
    }
}
