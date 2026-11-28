//
//  MousePeripheral.swift
//  BLEMouse
//
//  BLE 外设端核心：
//  - 建立 GATT 服务（TX notify / RX write / INFO read）并广播；
//  - 只接受 1 台中心设备（第一个订阅 TX 的电脑），订阅成功后立即停止广播；
//  - 事件进入队列，50Hz 合并成帧发送，20ms 一次 flush；
//  - 5 秒心跳、电量上报、RX 的 PING 应答；
//  - 断线/蓝牙关闭的状态机与自动休眠。
//
//  线程模型：所有 CoreBluetooth 回调都走主队列（queue: .main），
//  定时器也挂在主 RunLoop，因此内部状态无需加锁，但只能在主线程调用。
//

import Foundation
import CoreBluetooth
import UIKit

/// 手机作为 BLE 外设（GATT Server）的实现
final class MousePeripheral: NSObject {

    // MARK: - 状态

    /// 链路状态（驱动界面提示）
    enum LinkState: Equatable {
        /// 初始化中 / 蓝牙正在恢复
        case idle
        /// 正在广播，等待电脑连接
        case advertising
        /// 已有一台电脑订阅了事件流
        case connected
        /// 自动休眠：停止广播，等待用户轻点唤醒
        case sleeping
        /// 蓝牙未开启
        case bluetoothOff
        /// 蓝牙权限未授权
        case unauthorized
    }

    /// 当前状态
    private(set) var linkState: LinkState = .idle
    /// 状态变化回调（主线程）
    var onStateChange: ((LinkState) -> Void)?

    /// 是否已有一台电脑连接（订阅事件流）
    var isConnected: Bool {
        return currentCentral != nil && linkState == .connected
    }

    /// 已连接的电脑数量（本实现只接受 1 台）
    var connectedPeerCount: Int {
        return isConnected ? 1 : 0
    }

    // MARK: - CoreBluetooth 对象

    private var peripheralManager: CBPeripheralManager?
    private var service: CBMutableService?
    private var txCharacteristic: CBMutableCharacteristic?
    private var rxCharacteristic: CBMutableCharacteristic?
    private var infoCharacteristic: CBMutableCharacteristic?
    private var currentCentral: CBCentral?

    // MARK: - 事件队列

    /// 待发送事件（只保留最近 64 条，溢出时优先丢最旧的 MOVE）
    private var pendingEvents: [MouseEvent] = []
    private let maxPendingEvents = 64
    /// 发送失败（蓝牙发送队列满）后，等 peripheralManagerIsReady 再重试
    private var isReadyToSend = true
    /// 本地按钮状态（断线时清零，本端是状态权威）
    private var localButtons: UInt8 = 0

    // MARK: - 定时器

    /// 50Hz flush
    private var flushTimer: Timer?
    /// 5 秒心跳
    private var heartbeatTimer: Timer?
    /// 自动休眠倒计时
    private var autoSleepTimer: Timer?
    /// 广播/服务失败后的重试
    private var advertisingRetryTimer: Timer?
    /// updateValue 返回 false 后的兜底重试（正常情况下由 isReady 回调驱动）
    private var flushRetryTimer: Timer?

    // MARK: - 参数

    /// 50Hz = 20ms
    private let flushInterval: TimeInterval = 0.02
    /// 心跳周期
    private let heartbeatInterval: TimeInterval = 5.0
    /// 自动休眠秒数（0 = 不休眠）
    private var autoSleepSeconds: Int
    /// 广播失败重试次数
    private var advertisingRetryCount = 0
    /// 进程运行起点（用于心跳 uptime）
    private let startedAt = Date()

    // MARK: - 生命周期

    override init() {
        autoSleepSeconds = AppSettings.shared.autoSleepSeconds
        super.init()
        // 电量读取依赖电池监控；本对象只在主线程创建，这里的赋值满足主线程要求
        UIDevice.current.isBatteryMonitoringEnabled = true
        let options: [String: Any] = [CBPeripheralManagerOptionShowPowerAlertKey: true]
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main, options: options)
    }

    deinit {
        flushTimer?.invalidate()
        heartbeatTimer?.invalidate()
        autoSleepTimer?.invalidate()
        advertisingRetryTimer?.invalidate()
        flushRetryTimer?.invalidate()
    }

    // MARK: - 对外 API

    /// 开始广播 / 唤醒底层（VC 在 viewDidLoad 里调用一次即可）
    func start() {
        guard let manager = peripheralManager else { return }
        guard manager.state == .poweredOn else { return }
        if linkState == .sleeping {
            // 休眠中调用 start() 等价于唤醒
            wake()
            return
        }
        if service == nil {
            setupService()
        } else if currentCentral == nil {
            startAdvertising()
        }
        scheduleAutoSleep(seconds: autoSleepSeconds)
    }

    /// 入队一个事件（未连接时直接丢弃，避免无意义堆积）
    func enqueue(_ event: MouseEvent) {
        enqueue([event])
    }

    /// 批量入队事件
    func enqueue(_ events: [MouseEvent]) {
        guard !events.isEmpty else { return }
        guard linkState == .connected, currentCentral != nil else { return }
        for event in events {
            if case let .buttons(mask) = event {
                localButtons = mask
            }
            pendingEvents.append(event)
        }
        trimPendingEventsIfNeeded()
    }

    /// 立即进入休眠（仅在未连接时生效）
    func enterSleepNow() {
        guard currentCentral == nil else { return }
        enterSleep()
    }

    /// 更新自动休眠设置（0 = 不休眠），并重新计时
    func updateAutoSleep(seconds: Int) {
        autoSleepSeconds = max(0, seconds)
        scheduleAutoSleep(seconds: autoSleepSeconds)
    }

    /// 从休眠中唤醒：恢复广播
    func wake() {
        guard let manager = peripheralManager else { return }
        guard manager.state == .poweredOn else {
            // 蓝牙不可用：等 poweredOn 后由状态机自动恢复
            return
        }
        guard linkState == .sleeping else {
            if service == nil {
                setupService()
            }
            return
        }
        setState(.advertising)
        if service == nil {
            setupService()
        } else {
            startAdvertising()
        }
        scheduleAutoSleep(seconds: autoSleepSeconds)
    }

    /// 设置自动休眠倒计时（seconds <= 0 表示不休眠）
    func scheduleAutoSleep(seconds: Int) {
        autoSleepTimer?.invalidate()
        autoSleepTimer = nil
        autoSleepSeconds = max(0, seconds)
        guard seconds > 0 else { return }
        // 已连接 / 已在休眠时不需要倒计时
        guard currentCentral == nil, linkState != .sleeping else { return }

        let timer = Timer(timeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            self?.handleAutoSleepTimerFired()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoSleepTimer = timer
    }

    // MARK: - 服务与广播

    /// 创建并注册 GATT 服务（重复调用会先移除旧服务）
    private func setupService() {
        guard let manager = peripheralManager, manager.state == .poweredOn else { return }
        manager.stopAdvertising()
        manager.removeAllServices()

        let tx = CBMutableCharacteristic(type: MouseProtocol.txUUID,
                                         properties: [.notify],
                                         value: nil,
                                         permissions: [])
        let rx = CBMutableCharacteristic(type: MouseProtocol.rxUUID,
                                         properties: [.write, .writeWithoutResponse],
                                         value: nil,
                                         permissions: [.writeable])
        let info = CBMutableCharacteristic(type: MouseProtocol.infoUUID,
                                           properties: [.read],
                                           value: nil,
                                           permissions: [.readable])

        let newService = CBMutableService(type: MouseProtocol.serviceUUID, primary: true)
        newService.characteristics = [tx, rx, info] as [CBCharacteristic]

        txCharacteristic = tx
        rxCharacteristic = rx
        infoCharacteristic = info
        service = newService

        manager.add(newService)
    }

    /// 开始广播（休眠 / 已连接时不广播）
    private func startAdvertising() {
        guard let manager = peripheralManager, manager.state == .poweredOn else { return }
        guard currentCentral == nil, linkState != .sleeping else { return }
        let advertisement: [String: Any] = [
            CBAdvertisementDataServiceUUIDsKey: [MouseProtocol.serviceUUID],
            CBAdvertisementDataLocalNameKey: MouseProtocol.advertisedName
        ]
        manager.startAdvertising(advertisement)
    }

    /// 广播失败后的延迟重试（最多 3 次）
    private func scheduleAdvertisingRetry() {
        advertisingRetryTimer?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.advertisingRetryTimer = nil
            guard let manager = self.peripheralManager, manager.state == .poweredOn else { return }
            guard self.currentCentral == nil, self.linkState != .sleeping else { return }
            self.startAdvertising()
        }
        RunLoop.main.add(timer, forMode: .common)
        advertisingRetryTimer = timer
    }

    /// 服务添加失败后的延迟重建（最多 3 次）
    private func scheduleServiceRetry() {
        advertisingRetryTimer?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.advertisingRetryTimer = nil
            guard self.currentCentral == nil, self.linkState != .sleeping else { return }
            self.setupService()
        }
        RunLoop.main.add(timer, forMode: .common)
        advertisingRetryTimer = timer
    }

    // MARK: - 连接管理

    /// 电脑订阅 TX：只接受第一台，订阅成功后立即停止广播
    private func handleCentralSubscribed(_ central: CBCentral) {
        guard linkState != .sleeping else { return }
        if let existing = currentCentral, existing.identifier != central.identifier {
            // 已有当前连接：第二台电脑直接忽略，不发任何数据，也不主动取消订阅
            return
        }
        currentCentral = central
        isReadyToSend = true
        autoSleepTimer?.invalidate()
        autoSleepTimer = nil
        peripheralManager?.stopAdvertising()
        setState(.connected)

        // 刚接入：先把按钮状态复位，再补一个心跳，让接收端立即有可用状态
        pendingEvents.removeAll(keepingCapacity: true)
        enqueue([.buttons(mask: 0), .heartbeat(uptime: uptimeSeconds(), battery: batteryPercent())])
        startTimers()
    }

    /// 电脑断开订阅（只处理当前连接）
    private func handleCentralUnsubscribed(_ central: CBCentral) {
        guard let existing = currentCentral, existing.identifier == central.identifier else { return }
        handleDisconnect()
    }

    /// 断线：停定时器、按钮状态清零、重新广播并启动休眠倒计时
    private func handleDisconnect() {
        currentCentral = nil
        isReadyToSend = true
        pendingEvents.removeAll(keepingCapacity: true)
        localButtons = 0
        stopTimers()

        guard linkState != .sleeping else { return }
        guard let manager = peripheralManager, manager.state == .poweredOn else { return }
        setState(.advertising)
        startAdvertising()
        scheduleAutoSleep(seconds: autoSleepSeconds)
    }

    /// 蓝牙不可用（关闭 / 未授权 / 设备不支持）：停掉一切，等状态恢复
    private func handlePowerUnavailable(_ state: LinkState) {
        currentCentral = nil
        pendingEvents.removeAll(keepingCapacity: true)
        localButtons = 0
        isReadyToSend = true
        stopTimers()
        autoSleepTimer?.invalidate()
        autoSleepTimer = nil
        advertisingRetryTimer?.invalidate()
        advertisingRetryTimer = nil
        peripheralManager?.stopAdvertising()

        // 服务对象随蓝牙状态一起失效，置空以便恢复时重建
        service = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        infoCharacteristic = nil

        setState(state)
    }

    /// 蓝牙重新可用：重建服务并广播
    private func handlePoweredOn() {
        advertisingRetryCount = 0
        currentCentral = nil
        pendingEvents.removeAll(keepingCapacity: true)
        localButtons = 0
        isReadyToSend = true

        if linkState == .sleeping {
            // 休眠期间蓝牙恢复：保持休眠，等用户唤醒再重建
            service = nil
            txCharacteristic = nil
            rxCharacteristic = nil
            infoCharacteristic = nil
            return
        }

        service = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        infoCharacteristic = nil
        setupService()
        scheduleAutoSleep(seconds: autoSleepSeconds)
    }

    // MARK: - 定时器管理

    private func startTimers() {
        stopTimers()

        let flush = Timer(timeInterval: flushInterval, repeats: true) { [weak self] _ in
            self?.flushPendingEvents()
        }
        RunLoop.main.add(flush, forMode: .common)
        flushTimer = flush

        let heartbeat = Timer(timeInterval: heartbeatInterval, repeats: true) { [weak self] _ in
            self?.sendHeartbeat()
        }
        RunLoop.main.add(heartbeat, forMode: .common)
        heartbeatTimer = heartbeat
    }

    private func stopTimers() {
        flushTimer?.invalidate()
        flushTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        flushRetryTimer?.invalidate()
        flushRetryTimer = nil
        isReadyToSend = true
    }

    private func handleAutoSleepTimerFired() {
        autoSleepTimer = nil
        guard currentCentral == nil else { return }
        guard linkState == .advertising || linkState == .idle else { return }
        enterSleep()
    }

    /// 进入休眠：停止广播与所有定时器
    private func enterSleep() {
        guard currentCentral == nil else { return }
        guard linkState != .sleeping else { return }
        // 只有在「广播中 / 初始化中」才允许自动休眠，避免把蓝牙关闭的提示覆盖成休眠
        guard linkState == .advertising || linkState == .idle else { return }
        stopTimers()
        peripheralManager?.stopAdvertising()
        autoSleepTimer?.invalidate()
        autoSleepTimer = nil
        pendingEvents.removeAll(keepingCapacity: true)
        setState(.sleeping)
    }

    // MARK: - 发送

    /// 发送循环：每 20ms 把队列里的事件合并成帧发送
    private func flushPendingEvents() {
        guard linkState == .connected, let central = currentCentral, let tx = txCharacteristic else { return }
        guard isReadyToSend else { return }
        guard !pendingEvents.isEmpty else { return }
        guard let manager = peripheralManager else { return }

        // 取出快照，合并连续 MOVE，编码成若干帧
        let snapshot = pendingEvents
        pendingEvents.removeAll(keepingCapacity: true)
        let limit = maxPayloadLength()
        let merged = mergeConsecutiveMoves(snapshot)
        // 单条 TLV 都放不下的事件（只可能是超长 TEXT）先剔除：
        // 这样「已发送事件数」可以直接当作 merged 的下标前缀，回滚不会错位
        let sendable = merged.filter { !FrameEncoder.encodeFrames([$0], maxBytes: limit).isEmpty }
        let frames = FrameEncoder.encodeFrames(sendable, maxBytes: limit)
        // 所有事件都超过单帧上限（协议里不会发生）：直接丢弃，避免反复重试
        guard !frames.isEmpty else { return }
        var sentEventCount = 0

        for frame in frames {
            if manager.updateValue(frame.data, for: tx, onSubscribedCentrals: [central]) {
                sentEventCount += frame.eventCount
            } else {
                // 蓝牙发送队列满：未发出的事件放回队首，等 isReady 回调重发
                isReadyToSend = false
                scheduleFlushRetry()
                break
            }
        }

        if sentEventCount < sendable.count {
            let remaining = Array(sendable[sentEventCount...])
            pendingEvents.insert(contentsOf: remaining, at: 0)
            trimPendingEventsIfNeeded()
        } else {
            flushRetryTimer?.invalidate()
            flushRetryTimer = nil
        }
    }

    /// updateValue 失败后的兜底：即使 isReady 回调没来，也能自愈
    private func scheduleFlushRetry() {
        guard flushRetryTimer == nil else { return }
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.flushRetryTimer = nil
            self.isReadyToSend = true
            self.flushPendingEvents()
        }
        RunLoop.main.add(timer, forMode: .common)
        flushRetryTimer = timer
    }

    /// 当前对端单次可接收的最大字节数（协议上限 120，最少按 20 兜底）
    private func maxPayloadLength() -> Int {
        let mtu = currentCentral?.maximumUpdateValueLength ?? 20
        return max(20, min(mtu, MouseProtocol.maxFrameBytes))
    }

    /// 把连续的 MOVE 累加成一个，减少带宽占用（Int16 溢出做截断保护）
    private func mergeConsecutiveMoves(_ events: [MouseEvent]) -> [MouseEvent] {
        var result: [MouseEvent] = []
        result.reserveCapacity(events.count)

        var accumulatorX = 0
        var accumulatorY = 0
        var hasAccumulatedMove = false

        func flushAccumulatedMove() {
            guard hasAccumulatedMove else { return }
            result.append(.move(dx: self.clampToInt16(accumulatorX), dy: self.clampToInt16(accumulatorY)))
            accumulatorX = 0
            accumulatorY = 0
            hasAccumulatedMove = false
        }

        for event in events {
            if case let .move(dx, dy) = event {
                accumulatorX = clampToInt32(accumulatorX + Int(dx))
                accumulatorY = clampToInt32(accumulatorY + Int(dy))
                hasAccumulatedMove = true
            } else {
                flushAccumulatedMove()
                result.append(event)
            }
        }
        flushAccumulatedMove()
        return result
    }

    /// 队列上限 64：溢出时优先丢最旧的 MOVE，点击类事件保留
    private func trimPendingEventsIfNeeded() {
        guard pendingEvents.count > maxPendingEvents else { return }
        var overflow = pendingEvents.count - maxPendingEvents
        var index = 0
        while overflow > 0 && index < pendingEvents.count {
            if case .move = pendingEvents[index] {
                pendingEvents.remove(at: index)
                overflow -= 1
            } else {
                index += 1
            }
        }
        if overflow > 0 {
            let dropCount = min(overflow, pendingEvents.count)
            pendingEvents.removeFirst(dropCount)
        }
    }

    // MARK: - 心跳 / 电量

    private func sendHeartbeat() {
        guard linkState == .connected else { return }
        enqueue(.heartbeat(uptime: uptimeSeconds(), battery: batteryPercent()))
    }

    /// 进程运行秒数（uint32）
    private func uptimeSeconds() -> UInt32 {
        let seconds = Int(Date().timeIntervalSince(startedAt))
        return UInt32(clamping: max(0, seconds))
    }

    /// 电量百分比，未知返回 -1
    private func batteryPercent() -> Int8 {
        let device = UIDevice.current
        guard device.isBatteryMonitoringEnabled else { return -1 }
        let level = device.batteryLevel
        guard level >= 0 else { return -1 }
        let percent = Int((level * 100.0).rounded())
        return Int8(clamping: min(max(percent, 0), 100))
    }

    /// INFO 特征值：BLEMouse|v1|<设备名>|<电量>|<App版本>
    private func infoString() -> String {
        let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let version = bundleVersion ?? MouseProtocol.appVersion
        let battery = batteryPercent()
        let batteryText = battery < 0 ? "-1" : "\(battery)"
        let deviceName = UIDevice.current.name
        return "\(MouseProtocol.infoPrefix)\(deviceName)|\(batteryText)|\(version)"
    }

    // MARK: - 数值截断

    private func clampToInt16(_ value: Int) -> Int16 {
        let lower = Int(Int16.min)
        let upper = Int(Int16.max)
        return Int16(min(max(value, lower), upper))
    }

    private func clampToInt32(_ value: Int) -> Int {
        return min(max(value, Int(Int32.min)), Int(Int32.max))
    }

    // MARK: - 状态切换

    /// 统一的状态出口：保证只在真正变化时回调，且回调在主线程
    private func setState(_ newState: LinkState) {
        guard linkState != newState else { return }
        linkState = newState
        onStateChange?(newState)
    }
}

// MARK: - CBPeripheralManagerDelegate

extension MousePeripheral: CBPeripheralManagerDelegate {

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            handlePoweredOn()
        case .poweredOff:
            handlePowerUnavailable(.bluetoothOff)
        case .unauthorized:
            handlePowerUnavailable(.unauthorized)
        case .unsupported:
            // 本协议只支持 BLE；老设备归入「蓝牙不可用」
            handlePowerUnavailable(.bluetoothOff)
        case .resetting:
            handlePowerUnavailable(.idle)
        case .unknown:
            // 初始状态，等系统的最终回调
            break
        @unknown default:
            break
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if error != nil {
            advertisingRetryCount += 1
            if advertisingRetryCount <= 3 {
                scheduleAdvertisingRetry()
            }
            return
        }
        advertisingRetryCount = 0
        guard currentCentral == nil, linkState != .sleeping else { return }
        setState(.advertising)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if error != nil {
            advertisingRetryCount += 1
            if advertisingRetryCount <= 3 {
                scheduleServiceRetry()
            }
            return
        }
        guard currentCentral == nil, linkState != .sleeping else { return }
        startAdvertising()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        // 只有 TX（事件流）订阅才代表「电脑连上了」
        guard characteristic.uuid == MouseProtocol.txUUID else { return }
        handleCentralSubscribed(central)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == MouseProtocol.txUUID else { return }
        handleCentralUnsubscribed(central)
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        isReadyToSend = true
        flushRetryTimer?.invalidate()
        flushRetryTimer = nil
        flushPendingEvents()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard request.characteristic.uuid == MouseProtocol.infoUUID else {
            peripheral.respond(to: request, withResult: .readNotPermitted)
            return
        }
        guard let data = infoString().data(using: .utf8) else {
            peripheral.respond(to: request, withResult: .unlikelyError)
            return
        }
        let offset = request.offset
        guard offset >= 0, offset <= data.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = data.subdata(in: offset..<data.count)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        // 一次写入可能带多个 request；按 ATT 规范只 respond 第一个
        guard let first = requests.first else { return }
        guard first.characteristic.uuid == MouseProtocol.rxUUID else {
            // 只允许写 RX；其它特征（如只读的 INFO）明确拒绝，便于对端排查
            peripheral.respond(to: first, withResult: .writeNotPermitted)
            return
        }
        handleCommandData(first.value)
        peripheral.respond(to: first, withResult: .success)
    }

    /// 解析 RX 写入：0x07 CMD + 0x01 PING → 立即回一个心跳
    private func handleCommandData(_ data: Data?) {
        guard let data = data, !data.isEmpty else { return }
        let bytes = [UInt8](data)
        guard bytes[0] == MouseProtocol.EventType.command.rawValue else { return }
        guard bytes.count >= 2 else { return }
        if bytes[1] == MouseProtocol.Command.ping.rawValue {
            sendHeartbeat()
        }
    }
}
