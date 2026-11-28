//
//  AppDelegate.swift
//  BLEMouse
//
//  传统 AppDelegate 启动方式（Info.plist 未配置 Scene manifest，故不使用 SceneDelegate）。
//

import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // 先注册设置默认值，保证后续读取到的都是合法值
        AppSettings.shared.registerDefaults()

        let mainWindow = UIWindow(frame: UIScreen.main.bounds)
        mainWindow.backgroundColor = UIColor(red: 0.043, green: 0.071, blue: 0.125, alpha: 1)
        mainWindow.rootViewController = TouchPadViewController()
        mainWindow.makeKeyAndVisible()
        window = mainWindow

        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // 退出前恢复系统自动锁屏
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
