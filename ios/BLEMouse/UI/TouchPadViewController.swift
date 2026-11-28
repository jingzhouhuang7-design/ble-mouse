//
//  TouchPadViewController.swift
//  BLEMouse
//
//  主界面：顶部状态胶囊 / 中部触控板 / 底部提示条 / 休眠遮罩。
//  所有鼠标手势都加在 touchArea 上，转换成协议事件交给 MousePeripheral 发送。
//
//  线程：手势回调、状态回调、定时器都在主线程。
//

import UIKit

/// 主界面
final class TouchPadViewController: UIViewController {

    // MARK: - 调色板

    private enum Palette {
        /// #0B1220
        static let backgroundTop = UIColor(red: 0.043, green: 0.071, blue: 0.125, alpha: 1)
        /// #16233B
        static let backgroundBottom = UIColor(red: 0.086, green: 0.137, blue: 0.231, alpha: 1)
        static let accent = UIColor(red: 0.37, green: 0.62, blue: 1.0, alpha: 1)
        /// 已连接
        static let connected = UIColor(red: 0.28, green: 0.85, blue: 0.52, alpha: 1)
        /// 广播 / 准备中
        static let waiting = UIColor(white: 0.62, alpha: 1.0)
        /// 休眠
        static let sleeping = UIColor(red: 1.0, green: 0.68, blue: 0.26, alpha: 1)
        /// 蓝牙不可用
        static let unavailable = UIColor(red: 1.0, green: 0.38, blue: 0.38, alpha: 1)
    }

    // MARK: - 依赖

    private let settings = AppSettings.shared
    private lazy var peripheral = MousePeripheral()

    // MARK: - 视图

    private let gradientLayer = CAGradientLayer()
    private let headerView = UIView()
    private let statusPill = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let batteryLabel = UILabel()
    private let settingsButton = UIButton(type: .system)

    private let touchArea = UIView()
    private let dividerView = UIView()
    private let leftZoneLabel = UILabel()
    private let rightZoneLabel = UILabel()
    private let guideLabel = UILabel()
    private let centerHintLabel = UILabel()
    private let footerLabel = UILabel()

    private let sleepCover = UIView()
    private let sleepMoonLabel = UILabel()
    private let sleepTitleLabel = UILabel()
    private let sleepSubtitleLabel = UILabel()

    // MARK: - 手势

    private let singleFingerPan = UIPanGestureRecognizer()
    private let twoFingerPan = UIPanGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let singleTap = UITapGestureRecognizer()
    private let threeFingerTap = UITapGestureRecognizer()
    private let longPress = UILongPressGestureRecognizer()
    private let sleepCoverTap = UITapGestureRecognizer()

    // MARK: - 手势状态（全部主线程访问）

    /// 长按是否已触发（进入拖拽模式）
    private var isDragging = false
    /// 拖拽期间是否真的产生过位移（决定松手时是点击还是结束拖拽）
    private var dragDidMove = false
    /// 双指滚动的累积位移（不足 1 格时先攒着）
    private var scrollAccumulator: CGFloat = 0
    /// 长按结束后的一小段时间内忽略单击，避免「长按 + 单击」重复触发
    private var suppressTapUntil = Date.distantPast
    /// 双指滚动进行中：此时忽略单指 MOVE，避免「边滚动边移动」
    private var isScrolling = false
    /// 单指移动的浮点残差：低灵敏度下亚像素位移先攒着，不丢
    private var moveResidual = CGPoint.zero

    // MARK: - 其他

    private var batteryTimer: Timer?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 主界面整体使用深色外观（与设置页、状态栏风格一致）
        overrideUserInterfaceStyle = .dark
        setupBackground()
        setupSubviews()
        setupConstraints()
        setupGestures()
        setupObservers()
        setupPeripheral()

        refreshBatteryLabel()
        apply(state: peripheral.linkState)
        peripheral.updateAutoSleep(seconds: settings.autoSleepSeconds)
        peripheral.start()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从设置页返回：同步屏幕常亮、电量与提示文案
        refreshBatteryLabel()
        apply(state: peripheral.linkState)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gradientLayer.frame = view.bounds
    }

    deinit {
        batteryTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 背景

    private func setupBackground() {
        view.backgroundColor = Palette.backgroundTop
        gradientLayer.colors = [Palette.backgroundTop.cgColor, Palette.backgroundBottom.cgColor]
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        view.layer.insertSublayer(gradientLayer, at: 0)
    }

    // MARK: - 视图搭建

    private func setupSubviews() {
        setupHeader()
        setupTouchArea()
        setupFooter()
        setupSleepCover()
    }

    private func setupHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerView)

        // 状态胶囊：圆点 + 文案
        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.backgroundColor = UIColor(white: 1.0, alpha: 0.08)
        statusPill.layer.cornerRadius = 17
        statusPill.clipsToBounds = true
        headerView.addSubview(statusPill)

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.backgroundColor = Palette.waiting
        statusDot.layer.cornerRadius = 4
        statusPill.addSubview(statusDot)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = UIColor(white: 1.0, alpha: 0.92)
        statusLabel.text = "正在准备…"
        statusPill.addSubview(statusLabel)

        // 电量
        batteryLabel.translatesAutoresizingMaskIntoConstraints = false
        batteryLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        batteryLabel.textColor = UIColor(white: 1.0, alpha: 0.58)
        batteryLabel.textAlignment = .right
        batteryLabel.text = "--"
        headerView.addSubview(batteryLabel)

        // 设置按钮（系统图标拿不到时退化为文字）
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        if let gearImage = UIImage(systemName: "gearshape.fill") {
            settingsButton.setImage(gearImage, for: .normal)
        } else {
            settingsButton.setTitle("设置", for: .normal)
            settingsButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        }
        settingsButton.tintColor = UIColor(white: 1.0, alpha: 0.75)
        settingsButton.addTarget(self, action: #selector(openSettingsTapped), for: .touchUpInside)
        headerView.addSubview(settingsButton)
    }

    private func setupTouchArea() {
        touchArea.translatesAutoresizingMaskIntoConstraints = false
        touchArea.backgroundColor = UIColor(white: 1.0, alpha: 0.045)
        touchArea.layer.cornerRadius = 26
        touchArea.layer.borderWidth = hairline
        touchArea.layer.borderColor = UIColor(white: 1.0, alpha: 0.07).cgColor
        touchArea.clipsToBounds = true
        touchArea.isMultipleTouchEnabled = true
        view.addSubview(touchArea)

        // 中间 1px 竖分割线
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = UIColor(white: 1.0, alpha: 0.15)
        touchArea.addSubview(dividerView)

        // 左右半屏的淡标签
        leftZoneLabel.translatesAutoresizingMaskIntoConstraints = false
        leftZoneLabel.text = "左键"
        leftZoneLabel.font = .systemFont(ofSize: 12, weight: .medium)
        leftZoneLabel.textColor = UIColor(white: 1.0, alpha: 0.22)
        touchArea.addSubview(leftZoneLabel)

        rightZoneLabel.translatesAutoresizingMaskIntoConstraints = false
        rightZoneLabel.text = "右键"
        rightZoneLabel.font = .systemFont(ofSize: 12, weight: .medium)
        rightZoneLabel.textColor = UIColor(white: 1.0, alpha: 0.22)
        touchArea.addSubview(rightZoneLabel)

        // 操作提示（居中偏上）
        guideLabel.translatesAutoresizingMaskIntoConstraints = false
        guideLabel.text = "滑动 = 移动光标\n左半双击 = 左键\n右半双击 = 右键\n双指滑动 = 滚动\n长按拖动 = 拖拽"
        guideLabel.numberOfLines = 0
        guideLabel.textAlignment = .center
        guideLabel.font = .systemFont(ofSize: 13, weight: .regular)
        guideLabel.textColor = .white
        guideLabel.alpha = 0.55
        touchArea.addSubview(guideLabel)

        // 未连接提示（仅广播中显示）
        centerHintLabel.translatesAutoresizingMaskIntoConstraints = false
        centerHintLabel.text = "请在电脑上运行接收端，然后保持此页面打开"
        centerHintLabel.numberOfLines = 0
        centerHintLabel.textAlignment = .center
        centerHintLabel.font = .systemFont(ofSize: 12, weight: .regular)
        centerHintLabel.textColor = UIColor(white: 1.0, alpha: 0.4)
        centerHintLabel.isHidden = true
        touchArea.addSubview(centerHintLabel)
    }

    private func setupFooter() {
        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.text = "正在初始化…"
        footerLabel.font = .systemFont(ofSize: 12, weight: .regular)
        footerLabel.textColor = UIColor(white: 1.0, alpha: 0.45)
        footerLabel.textAlignment = .center
        footerLabel.numberOfLines = 0
        view.addSubview(footerLabel)
    }

    private func setupSleepCover() {
        // 全屏休眠遮罩：默认完全透明且不拦截触摸
        sleepCover.translatesAutoresizingMaskIntoConstraints = false
        sleepCover.backgroundColor = UIColor(white: 0.0, alpha: 0.92)
        sleepCover.alpha = 0.0
        sleepCover.isUserInteractionEnabled = false
        view.addSubview(sleepCover)

        sleepMoonLabel.translatesAutoresizingMaskIntoConstraints = false
        sleepMoonLabel.text = "🌙"
        sleepMoonLabel.font = .systemFont(ofSize: 46)
        sleepMoonLabel.textAlignment = .center
        sleepCover.addSubview(sleepMoonLabel)

        sleepTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sleepTitleLabel.text = "休眠中"
        sleepTitleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        sleepTitleLabel.textColor = UIColor(white: 1.0, alpha: 0.92)
        sleepTitleLabel.textAlignment = .center
        sleepCover.addSubview(sleepTitleLabel)

        sleepSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sleepSubtitleLabel.text = "轻点屏幕唤醒"
        sleepSubtitleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        sleepSubtitleLabel.textColor = UIColor(white: 1.0, alpha: 0.5)
        sleepSubtitleLabel.textAlignment = .center
        sleepCover.addSubview(sleepSubtitleLabel)
    }

    private func setupConstraints() {
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            // 顶部
            headerView.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: 4),
            headerView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: 18),
            headerView.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -18),
            headerView.heightAnchor.constraint(equalToConstant: 36),

            statusPill.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            statusPill.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            statusPill.heightAnchor.constraint(equalToConstant: 34),

            statusDot.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 12),
            statusDot.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),

            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -14),
            statusLabel.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),

            settingsButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            settingsButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 36),
            settingsButton.heightAnchor.constraint(equalToConstant: 36),

            batteryLabel.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -12),
            batteryLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            batteryLabel.leadingAnchor.constraint(greaterThanOrEqualTo: statusPill.trailingAnchor, constant: 8),

            // 触控板
            touchArea.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 14),
            touchArea.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: 16),
            touchArea.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -16),
            touchArea.bottomAnchor.constraint(equalTo: footerLabel.topAnchor, constant: -14),

            // 中间分割线与左右标签
            dividerView.centerXAnchor.constraint(equalTo: touchArea.centerXAnchor),
            dividerView.topAnchor.constraint(equalTo: touchArea.topAnchor, constant: 28),
            dividerView.bottomAnchor.constraint(equalTo: touchArea.bottomAnchor, constant: -28),
            dividerView.widthAnchor.constraint(equalToConstant: hairline),

            leftZoneLabel.leadingAnchor.constraint(equalTo: touchArea.leadingAnchor, constant: 20),
            leftZoneLabel.bottomAnchor.constraint(equalTo: touchArea.bottomAnchor, constant: -20),

            rightZoneLabel.trailingAnchor.constraint(equalTo: touchArea.trailingAnchor, constant: -20),
            rightZoneLabel.bottomAnchor.constraint(equalTo: touchArea.bottomAnchor, constant: -20),

            guideLabel.centerXAnchor.constraint(equalTo: touchArea.centerXAnchor),
            guideLabel.centerYAnchor.constraint(equalTo: touchArea.centerYAnchor, constant: -56),
            guideLabel.leadingAnchor.constraint(greaterThanOrEqualTo: touchArea.leadingAnchor, constant: 24),
            guideLabel.trailingAnchor.constraint(lessThanOrEqualTo: touchArea.trailingAnchor, constant: -24),

            centerHintLabel.centerXAnchor.constraint(equalTo: touchArea.centerXAnchor),
            centerHintLabel.topAnchor.constraint(equalTo: guideLabel.bottomAnchor, constant: 20),
            centerHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: touchArea.leadingAnchor, constant: 24),
            centerHintLabel.trailingAnchor.constraint(lessThanOrEqualTo: touchArea.trailingAnchor, constant: -24),

            // 底部提示条
            footerLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            footerLabel.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor, constant: -8),
            footerLabel.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 16),
            footerLabel.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -16),

            // 休眠遮罩（覆盖全屏，含安全区）
            sleepCover.topAnchor.constraint(equalTo: view.topAnchor),
            sleepCover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sleepCover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sleepCover.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            sleepMoonLabel.centerXAnchor.constraint(equalTo: sleepCover.centerXAnchor),
            sleepMoonLabel.bottomAnchor.constraint(equalTo: sleepCover.centerYAnchor, constant: -18),

            sleepTitleLabel.centerXAnchor.constraint(equalTo: sleepCover.centerXAnchor),
            sleepTitleLabel.topAnchor.constraint(equalTo: sleepCover.centerYAnchor, constant: 4),

            sleepSubtitleLabel.centerXAnchor.constraint(equalTo: sleepCover.centerXAnchor),
            sleepSubtitleLabel.topAnchor.constraint(equalTo: sleepTitleLabel.bottomAnchor, constant: 10)
        ])
    }

    /// 1 像素线宽
    private var hairline: CGFloat {
        return 1.0 / max(UIScreen.main.scale, 1.0)
    }

    // MARK: - 手势

    private func setupGestures() {
        // 单指拖动：移动光标（长按拖拽时同时负责把位移发出去）
        singleFingerPan.minimumNumberOfTouches = 1
        singleFingerPan.maximumNumberOfTouches = 1
        singleFingerPan.cancelsTouchesInView = false
        singleFingerPan.delegate = self
        singleFingerPan.addTarget(self, action: #selector(handleSingleFingerPan(_:)))

        // 双指拖动：滚动
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.cancelsTouchesInView = false
        twoFingerPan.delegate = self
        twoFingerPan.addTarget(self, action: #selector(handleTwoFingerPan(_:)))

        // 双击：左 / 右半屏
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1
        doubleTap.cancelsTouchesInView = false
        doubleTap.addTarget(self, action: #selector(handleDoubleTap(_:)))

        // 单击：唤醒 / 可选左键；必须等双击判定失败
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.require(toFail: doubleTap)
        singleTap.addTarget(self, action: #selector(handleSingleTap(_:)))

        // 三指轻点：中键
        threeFingerTap.numberOfTapsRequired = 1
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.cancelsTouchesInView = false
        threeFingerTap.addTarget(self, action: #selector(handleThreeFingerTap(_:)))

        // 长按：拖拽（松开时未移动则视为左键单击）
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 8
        longPress.numberOfTouchesRequired = 1
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))

        touchArea.addGestureRecognizer(longPress)
        touchArea.addGestureRecognizer(singleFingerPan)
        touchArea.addGestureRecognizer(twoFingerPan)
        touchArea.addGestureRecognizer(threeFingerTap)
        touchArea.addGestureRecognizer(doubleTap)
        touchArea.addGestureRecognizer(singleTap)

        // 休眠遮罩轻点唤醒
        sleepCoverTap.addTarget(self, action: #selector(handleSleepCoverTapped(_:)))
        sleepCoverTap.cancelsTouchesInView = false
        sleepCover.addGestureRecognizer(sleepCoverTap)
    }

    // MARK: - 单指拖动

    @objc private func handleSingleFingerPan(_ gesture: UIPanGestureRecognizer) {
        guard peripheral.linkState != .sleeping else {
            if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                endDragIfNeeded()
            }
            return
        }
        switch gesture.state {
        case .began:
            moveResidual = .zero
            gesture.setTranslation(.zero, in: touchArea)
        case .changed:
            // 双指滚动进行中：单指 pan 不再发 MOVE（防止滚动手势里混入光标位移）
            guard !isScrolling else {
                gesture.setTranslation(.zero, in: touchArea)
                return
            }
            let translation = gesture.translation(in: touchArea)
            gesture.setTranslation(.zero, in: touchArea)
            sendMove(translation: translation)
        case .ended, .cancelled, .failed:
            endDragIfNeeded()
        default:
            break
        }
    }

    /// 把触摸位移按灵敏度换算成 MOVE 事件（带浮点残差，低灵敏度下不丢小位移）
    private func sendMove(translation: CGPoint) {
        guard peripheral.linkState == .connected else { return }
        let sensitivity = CGFloat(settings.sensitivity)
        moveResidual.x += translation.x * sensitivity
        moveResidual.y += translation.y * sensitivity

        let moveX = clampToInt16(moveResidual.x)
        let moveY = clampToInt16(moveResidual.y)
        guard moveX != 0 || moveY != 0 else { return }
        moveResidual.x -= CGFloat(moveX)
        moveResidual.y -= CGFloat(moveY)

        // 长按进入拖拽模式后，只有真正产生位移才按下左键：
        // 保证顺序是 BUTTONS(1) → MOVE…，长按不动则只是一次 CLICK(1)
        if isDragging && !dragDidMove {
            dragDidMove = true
            peripheral.enqueue(.buttons(mask: MouseButton.left.rawValue))
        }
        peripheral.enqueue(.move(dx: moveX, dy: moveY))
    }

    // MARK: - 双指滚动

    @objc private func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
        guard peripheral.linkState == .connected else {
            isScrolling = false
            scrollAccumulator = 0
            return
        }
        switch gesture.state {
        case .began:
            isScrolling = true
            scrollAccumulator = 0
            gesture.setTranslation(.zero, in: touchArea)
        case .changed:
            let translation = gesture.translation(in: touchArea)
            gesture.setTranslation(.zero, in: touchArea)
            scrollAccumulator += translation.y

            // 40pt 约等于一格（半格滚轮 × 协议 1 单位）
            let notchDistance: CGFloat = 40
            var notches = Int(scrollAccumulator / notchDistance)
            guard notches != 0 else { return }
            scrollAccumulator -= CGFloat(notches) * notchDistance

            // 每个事件限制在 -8...8，过多时拆成多个事件
            while notches != 0 {
                let step = min(max(notches, -8), 8)
                // 协议：dy > 0 = 滚轮向上。
                // 自然滚动：手指下滑（translation.y > 0）→ dy > 0（内容向下跟手）
                let dy = settings.naturalScroll ? step : -step
                peripheral.enqueue(.scroll(dx: 0, dy: Int8(clamping: dy)))
                notches -= step
            }
        default:
            isScrolling = false
            scrollAccumulator = 0
        }
    }

    // MARK: - 点击手势

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if peripheral.linkState == .sleeping {
            wakeFromSleep()
            return
        }
        guard peripheral.linkState == .connected else { return }
        // 判定按整屏的左右半边
        let x = gesture.location(in: view).x
        var isLeftHalf = x < view.bounds.midX
        if settings.swapHalves {
            isLeftHalf.toggle()
        }
        let button = isLeftHalf ? MouseButton.left.rawValue : MouseButton.right.rawValue
        peripheral.enqueue(.click(button: button))
        Haptics.click()
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        if peripheral.linkState == .sleeping {
            wakeFromSleep()
            return
        }
        guard peripheral.linkState == .connected else { return }
        // 长按结束后紧跟着的单击忽略
        guard Date() >= suppressTapUntil else { return }
        guard settings.singleTapClick else { return }
        peripheral.enqueue(.click(button: MouseButton.left.rawValue))
        Haptics.tap()
    }

    @objc private func handleThreeFingerTap(_ gesture: UITapGestureRecognizer) {
        if peripheral.linkState == .sleeping {
            wakeFromSleep()
            return
        }
        guard peripheral.linkState == .connected else { return }
        peripheral.enqueue(.click(button: MouseButton.middle.rawValue))
        Haptics.click()
    }

    // MARK: - 长按拖拽

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard peripheral.linkState != .sleeping else {
            if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                endDragIfNeeded()
            }
            return
        }
        switch gesture.state {
        case .began:
            guard peripheral.linkState == .connected else { return }
            isDragging = true
            dragDidMove = false
            // 左键「按下」推迟到真正发生位移时（sendMove 里），
            // 这样长按不动只会产生一次 CLICK，不会残留按下状态
            Haptics.click()

        case .ended:
            if dragDidMove {
                // 拖拽结束：抬手
                endDragIfNeeded()
            } else {
                // 长按后没有移动：视为一次左键单击
                // （没有按下过左键，直接发 CLICK，接收端会合成「按下 → 抬起」）
                isDragging = false
                dragDidMove = false
                if peripheral.linkState == .connected {
                    peripheral.enqueue(.click(button: MouseButton.left.rawValue))
                }
                Haptics.tap()
            }
            suppressTapUntil = Date().addingTimeInterval(0.4)

        case .cancelled, .failed:
            endDragIfNeeded()
            suppressTapUntil = Date().addingTimeInterval(0.4)

        default:
            break
        }
    }

    /// 结束拖拽：确保左键被释放（可重复调用）
    private func endDragIfNeeded() {
        guard isDragging else { return }
        let hadPressed = dragDidMove
        isDragging = false
        dragDidMove = false
        if hadPressed && peripheral.linkState == .connected {
            peripheral.enqueue(.buttons(mask: 0))
        }
    }

    // MARK: - 休眠 / 唤醒

    @objc private func handleSleepCoverTapped(_ gesture: UITapGestureRecognizer) {
        wakeFromSleep()
    }

    private func wakeFromSleep() {
        guard peripheral.linkState == .sleeping else { return }
        Haptics.tap()
        peripheral.wake()
    }

    private func applySleepOverlay(visible: Bool) {
        sleepCover.isUserInteractionEnabled = visible
        let targetAlpha: CGFloat = visible ? 1.0 : 0.0
        guard sleepCover.alpha != targetAlpha else { return }
        UIView.animate(withDuration: 0.25) { [weak self] in
            self?.sleepCover.alpha = targetAlpha
        }
    }

    // MARK: - 状态处理

    private func setupPeripheral() {
        // peripheral 回调统一走 [weak self]，避免循环引用
        peripheral.onStateChange = { [weak self] state in
            guard let self = self else { return }
            if state == .bluetoothOff || state == .unauthorized {
                Haptics.warning()
            }
            self.apply(state: state)
        }
    }

    private func apply(state: MousePeripheral.LinkState) {
        let statusText: String
        let dotColor: UIColor
        let footerText: String

        switch state {
        case .idle:
            statusText = "正在准备…"
            dotColor = Palette.waiting
            footerText = "蓝牙初始化中…"

        case .advertising:
            statusText = "正在等待电脑连接…"
            dotColor = Palette.waiting
            footerText = "正在广播 · 请在电脑上打开 BLEMouse Receiver"

        case .connected:
            statusText = "已连接 · 触控板已就绪"
            dotColor = Palette.connected
            footerText = "已连接 1 台电脑"

        case .sleeping:
            statusText = "休眠中 · 轻点唤醒"
            dotColor = Palette.sleeping
            footerText = "已进入休眠 · 轻点屏幕唤醒"

        case .bluetoothOff:
            statusText = "蓝牙未开启"
            dotColor = Palette.unavailable
            footerText = "请到「设置 → 蓝牙」中打开蓝牙"

        case .unauthorized:
            statusText = "未授权蓝牙"
            dotColor = Palette.unavailable
            footerText = "请在「设置」中允许 BLEMouse 使用蓝牙"
        }

        statusLabel.text = statusText
        statusDot.backgroundColor = dotColor
        footerLabel.text = footerText

        let isConnected = state == .connected
        let isSleeping = state == .sleeping

        // 连接成功后把操作提示淡出，但手势区域仍然保留
        UIView.animate(withDuration: 0.25) { [weak self] in
            self?.guideLabel.alpha = isConnected ? 0.25 : 0.55
        }
        centerHintLabel.isHidden = state != .advertising
        applySleepOverlay(visible: isSleeping)

        if !isConnected {
            resetGestureState()
        }
        updateIdleTimerState()
        refreshBatteryLabel()
    }

    private func resetGestureState() {
        isDragging = false
        dragDidMove = false
        isScrolling = false
        scrollAccumulator = 0
        moveResidual = .zero
        suppressTapUntil = .distantPast
    }

    private func updateIdleTimerState() {
        let keepAwake = settings.keepScreenAwake && peripheral.isConnected && peripheral.linkState != .sleeping
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    // MARK: - 电量

    private func setupObservers() {
        let center = NotificationCenter.default
        center.addObserver(self,
                           selector: #selector(batteryLevelDidChange(_:)),
                           name: UIDevice.batteryLevelDidChangeNotification,
                           object: nil)
        center.addObserver(self,
                           selector: #selector(handleAppDidBecomeActive(_:)),
                           name: UIApplication.didBecomeActiveNotification,
                           object: nil)

        // 兜底每 30 秒刷新一次电量
        let timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            self?.refreshBatteryLabel()
        }
        batteryTimer = timer
    }

    @objc private func batteryLevelDidChange(_ notification: Notification) {
        // 通知投递线程未做保证，统一回主线程刷新
        DispatchQueue.main.async { [weak self] in
            self?.refreshBatteryLabel()
        }
    }

    @objc private func refreshBatteryLabel() {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled {
            // 必须在主线程设置
            device.isBatteryMonitoringEnabled = true
        }
        let level = device.batteryLevel
        if level < 0 {
            batteryLabel.text = "--"
        } else {
            let percent = Int((level * 100.0).rounded())
            batteryLabel.text = "\(percent)%"
        }
    }

    @objc private func handleAppDidBecomeActive(_ notification: Notification) {
        refreshBatteryLabel()
        // 用户主动回到前台：如果正在休眠就唤醒
        if peripheral.linkState == .sleeping {
            peripheral.wake()
        }
        updateIdleTimerState()
    }

    // MARK: - 设置页

    @objc private func openSettingsTapped() {
        Haptics.tap()
        let settingsViewController = SettingsViewController()
        settingsViewController.onSettingsChanged = { [weak self] in
            guard let self = self else { return }
            self.peripheral.updateAutoSleep(seconds: self.settings.autoSleepSeconds)
            self.updateIdleTimerState()
            self.apply(state: self.peripheral.linkState)
        }

        let navigation = UINavigationController(rootViewController: settingsViewController)
        navigation.modalPresentationStyle = .pageSheet
        navigation.overrideUserInterfaceStyle = .dark
        if #available(iOS 15.0, *) {
            if let sheet = navigation.sheetPresentationController {
                sheet.detents = [.large()]
                sheet.prefersGrabberVisible = true
            }
        }
        present(navigation, animated: true, completion: nil)
    }
}

// MARK: - UIGestureRecognizerDelegate

extension TouchPadViewController: UIGestureRecognizerDelegate {

    /// 长按与单指拖动必须能同时识别：长按判定为拖拽后，位移仍由拖动继续发送
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 长按 × 单指拖动：长按判定为拖拽后，位移仍由拖动继续发送
        if gestureRecognizer === singleFingerPan && otherGestureRecognizer === longPress {
            return true
        }
        if gestureRecognizer === longPress && otherGestureRecognizer === singleFingerPan {
            return true
        }
        // 单指 × 双指拖动：允许「先落一指滑动、再落第二指滚动」的过渡
        //（双指期间由 isScrolling 抑制单指 MOVE）
        if gestureRecognizer === singleFingerPan && otherGestureRecognizer === twoFingerPan {
            return true
        }
        if gestureRecognizer === twoFingerPan && otherGestureRecognizer === singleFingerPan {
            return true
        }
        return false
    }
}

// MARK: - 数值截断

private extension TouchPadViewController {

    /// CGFloat → Int16，超出范围时截断（不崩溃）
    func clampToInt16(_ value: CGFloat) -> Int16 {
        let rounded = value.rounded()
        if rounded >= 32767.0 { return Int16.max }
        if rounded <= -32768.0 { return Int16.min }
        return Int16(rounded)
    }
}
