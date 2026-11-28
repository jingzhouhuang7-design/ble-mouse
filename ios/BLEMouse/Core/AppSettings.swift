//
//  AppSettings.swift
//  BLEMouse
//
//  本地设置：UserDefaults 持久化，键统一加 "blemouse." 前缀。
//  所有属性的 didSet 会立即写回 UserDefaults，不需要「保存」按钮。
//

import Foundation

/// 全局设置（单例）
final class AppSettings {

    /// 全局单例
    static let shared = AppSettings()

    /// 无设备连接时自动休眠的可选秒数（0 = 关闭）
    static let autoSleepOptions: [Int] = [0, 30, 60, 120, 300]

    /// 自动休眠选项对应的分段控件标题
    static let autoSleepTitles: [String] = ["关", "30秒", "1分", "2分", "5分"]

    /// UserDefaults 键（统一前缀，避免和系统/其它设置冲突）
    private enum Key {
        static let sensitivity = "blemouse.sensitivity"
        static let naturalScroll = "blemouse.naturalScroll"
        static let haptics = "blemouse.haptics"
        static let keepScreenAwake = "blemouse.keepScreenAwake"
        static let singleTapClick = "blemouse.singleTapClick"
        static let swapHalves = "blemouse.swapHalves"
        static let autoSleepSeconds = "blemouse.autoSleepSeconds"
    }

    /// 默认值（同时用于 register(defaults:)）
    private static let defaultValues: [String: Any] = [
        Key.sensitivity: 1.5,
        Key.naturalScroll: true,
        Key.haptics: true,
        Key.keepScreenAwake: true,
        Key.singleTapClick: false,
        Key.swapHalves: false,
        Key.autoSleepSeconds: 60
    ]

    private let defaults: UserDefaults

    // MARK: - 可持久化属性

    /// 光标灵敏度，范围 0.5 ... 3.0，默认 1.5
    var sensitivity: Double {
        didSet {
            let clamped = min(max(sensitivity, 0.5), 3.0)
            if clamped != sensitivity {
                // didSet 内再赋值会再次触发 didSet，第二次走 else 分支写盘
                sensitivity = clamped
            } else {
                defaults.set(sensitivity, forKey: Key.sensitivity)
            }
        }
    }

    /// 自然滚动：双指向上/下拖的方向是否与内容一致，默认开
    var naturalScroll: Bool {
        didSet { defaults.set(naturalScroll, forKey: Key.naturalScroll) }
    }

    /// 触感反馈，默认开
    var haptics: Bool {
        didSet { defaults.set(haptics, forKey: Key.haptics) }
    }

    /// 保持屏幕常亮（连接期间），默认开
    var keepScreenAwake: Bool {
        didSet { defaults.set(keepScreenAwake, forKey: Key.keepScreenAwake) }
    }

    /// 单击 = 左键，默认关
    var singleTapClick: Bool {
        didSet { defaults.set(singleTapClick, forKey: Key.singleTapClick) }
    }

    /// 左右半屏互换（双击判定），默认关
    var swapHalves: Bool {
        didSet { defaults.set(swapHalves, forKey: Key.swapHalves) }
    }

    /// 无设备连接时自动休眠秒数，取 AppSettings.autoSleepOptions，默认 60
    var autoSleepSeconds: Int {
        didSet {
            if AppSettings.autoSleepOptions.contains(autoSleepSeconds) {
                defaults.set(autoSleepSeconds, forKey: Key.autoSleepSeconds)
            } else {
                // 非法值（历史数据 / 手动改动）回落到默认 1 分钟
                autoSleepSeconds = 60
            }
        }
    }

    // MARK: - 初始化

    private init() {
        let defaults = UserDefaults.standard
        self.defaults = defaults
        // 先注册默认值，后面的取值就不会拿到 0 / false 这类无意义默认
        defaults.register(defaults: AppSettings.defaultValues)

        sensitivity = defaults.double(forKey: Key.sensitivity)
        naturalScroll = defaults.bool(forKey: Key.naturalScroll)
        haptics = defaults.bool(forKey: Key.haptics)
        keepScreenAwake = defaults.bool(forKey: Key.keepScreenAwake)
        singleTapClick = defaults.bool(forKey: Key.singleTapClick)
        swapHalves = defaults.bool(forKey: Key.swapHalves)
        autoSleepSeconds = defaults.integer(forKey: Key.autoSleepSeconds)

        // 归一化历史遗留的非法值（初始化期间给属性赋值不会触发 didSet）
        if !(0.5...3.0).contains(sensitivity) {
            sensitivity = 1.5
        }
        if !AppSettings.autoSleepOptions.contains(autoSleepSeconds) {
            autoSleepSeconds = 60
        }
    }

    /// 注册默认值（AppDelegate 启动时调用一次）
    func registerDefaults() {
        defaults.register(defaults: AppSettings.defaultValues)
    }

    // MARK: - 展示文案

    /// 自动休眠时长文案：关闭 / 30 秒 / 1 分钟 / 2 分钟 / 5 分钟
    var autoSleepLabel: String {
        switch autoSleepSeconds {
        case 0:
            return "关闭"
        case 30:
            return "30 秒"
        case 60:
            return "1 分钟"
        case 120:
            return "2 分钟"
        case 300:
            return "5 分钟"
        default:
            return "1 分钟"
        }
    }
}
