//
//  Haptics.swift
//  BLEMouse
//
//  触感反馈统一入口：统一尊重设置里的「触感反馈」开关。
//  每次调用创建一个短生命周期的 generator（ARC 立即释放），不会泄漏；
//  所有调用都发生在主线程（手势回调 / 开关回调）。
//

import UIKit

/// 触感反馈
enum Haptics {

    /// 轻触反馈（轻点、开关、滚动刻度等）
    static func tap() {
        guard AppSettings.shared.haptics else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.7)
    }

    /// 点击反馈（双击 / 三指 / 拖拽开始，比 tap 更实一点）
    static func click() {
        guard AppSettings.shared.haptics else { return }
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred(intensity: 1.0)
    }

    /// 警告反馈（蓝牙不可用等）
    static func warning() {
        guard AppSettings.shared.haptics else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.warning)
    }
}
