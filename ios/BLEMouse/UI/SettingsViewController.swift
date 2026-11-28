//
//  SettingsViewController.swift
//  BLEMouse
//
//  设置页：纯代码深色 UI（UIScrollView + UIStackView 卡片分组）。
//  所有修改立即写入 UserDefaults 并通过 onSettingsChanged 通知主界面，无需「保存」按钮。
//

import UIKit

/// 设置页
final class SettingsViewController: UIViewController {

    /// 设置变化回调（主界面据此同步自动休眠、屏幕常亮等）
    var onSettingsChanged: (() -> Void)?

    // MARK: - 调色板

    private enum Palette {
        static let background = UIColor(red: 0.043, green: 0.071, blue: 0.125, alpha: 1)
        static let accent = UIColor(red: 0.37, green: 0.62, blue: 1.0, alpha: 1)
        static let card = UIColor(white: 1.0, alpha: 0.06)
        static let separator = UIColor(white: 1.0, alpha: 0.08)
        static let secondaryText = UIColor(white: 1.0, alpha: 0.55)
    }

    // MARK: - 属性

    private let settings = AppSettings.shared

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let sensitivityValueLabel = UILabel()

    /// 灵敏度滑杆（需要保存引用以读取 / 显示当前值）
    private lazy var sensitivitySlider: UISlider = {
        let slider = UISlider()
        slider.minimumValue = 0.5
        slider.maximumValue = 3.0
        slider.value = Float(settings.sensitivity)
        slider.minimumTrackTintColor = Palette.accent
        slider.addTarget(self, action: #selector(sensitivityValueChanged(_:)), for: .valueChanged)
        return slider
    }()

    /// 自动休眠分段控件
    private lazy var autoSleepControl: UISegmentedControl = {
        let control = UISegmentedControl(items: AppSettings.autoSleepTitles)
        control.selectedSegmentIndex = 0
        control.selectedSegmentTintColor = Palette.accent
        control.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        control.addTarget(self, action: #selector(autoSleepValueChanged(_:)), for: .valueChanged)
        return control
    }()

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = Palette.background

        title = "设置"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成",
                                                            style: .done,
                                                            target: self,
                                                            action: #selector(closeTapped))

        setupScrollView()
        buildContent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 弹窗自带的导航栏也要是深色
        navigationController?.overrideUserInterfaceStyle = .dark
        navigationController?.navigationBar.tintColor = Palette.accent
    }

    // MARK: - 搭建 UI

    private func setupScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = true
        view.addSubview(scrollView)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 26
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 18),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -36),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    private func buildContent() {
        contentStack.addArrangedSubview(makeSection(title: "触控", rows: [
            makeSensitivityRow(),
            makeToggleRow(title: "自然滚动",
                          isOn: settings.naturalScroll,
                          action: #selector(naturalScrollChanged(_:))),
            makeToggleRow(title: "触感反馈",
                          isOn: settings.haptics,
                          action: #selector(hapticsChanged(_:))),
            makeToggleRow(title: "单击 = 左键",
                          isOn: settings.singleTapClick,
                          action: #selector(singleTapClickChanged(_:))),
            makeToggleRow(title: "左右半屏互换",
                          isOn: settings.swapHalves,
                          action: #selector(swapHalvesChanged(_:)))
        ]))

        contentStack.addArrangedSubview(makeSection(title: "屏幕与省电", rows: [
            makeToggleRow(title: "保持屏幕常亮",
                          isOn: settings.keepScreenAwake,
                          action: #selector(keepScreenAwakeChanged(_:))),
            makeAutoSleepRow()
        ]))

        contentStack.addArrangedSubview(makeSection(title: "关于", rows: [
            makeValueRow(title: "版本", value: "1.0.0（协议 v1）"),
            makeParagraphRow("本 App 不是系统级蓝牙鼠标：iOS 不允许第三方 App 作为蓝牙 HID 设备，需要在电脑上运行配套接收端（BLEMouse Receiver）才能使用。")
        ]))
    }

    // MARK: - 卡片与行

    private func makeSection(title: String, rows: [UIView]) -> UIStackView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = UIColor(white: 1.0, alpha: 0.45)

        let section = UIStackView(arrangedSubviews: [titleLabel, makeCard(rows: rows)])
        section.axis = .vertical
        section.spacing = 8
        return section
    }

    private func makeCard(rows: [UIView]) -> UIStackView {
        let card = UIStackView()
        card.axis = .vertical
        card.spacing = 0
        card.backgroundColor = Palette.card
        card.layer.cornerRadius = 14
        card.clipsToBounds = true
        card.isLayoutMarginsRelativeArrangement = true
        card.layoutMargins = UIEdgeInsets(top: 2, left: 16, bottom: 2, right: 16)

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = UIView()
                separator.translatesAutoresizingMaskIntoConstraints = false
                separator.backgroundColor = Palette.separator
                separator.heightAnchor.constraint(equalToConstant: hairline).isActive = true
                card.addArrangedSubview(separator)
            }
            card.addArrangedSubview(row)
        }
        return card
    }

    private func makeToggleRow(title: String, isOn: Bool, action: Selector) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15)
        titleLabel.textColor = .white

        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.onTintColor = Palette.accent
        toggle.addTarget(self, action: action, for: .valueChanged)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [titleLabel, toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return row
    }

    private func makeSensitivityRow() -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = "灵敏度"
        titleLabel.font = .systemFont(ofSize: 15)
        titleLabel.textColor = .white

        sensitivityValueLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        sensitivityValueLabel.textColor = Palette.accent
        sensitivityValueLabel.textAlignment = .right
        sensitivityValueLabel.text = String(format: "%.1f×", settings.sensitivity)

        let titleRow = UIStackView(arrangedSubviews: [titleLabel, sensitivityValueLabel])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 12

        let row = UIStackView(arrangedSubviews: [titleRow, sensitivitySlider])
        row.axis = .vertical
        row.spacing = 6
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
        return row
    }

    private func makeAutoSleepRow() -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = "无设备连接时自动休眠"
        titleLabel.font = .systemFont(ofSize: 15)
        titleLabel.textColor = .white

        let index = AppSettings.autoSleepOptions.firstIndex(of: settings.autoSleepSeconds) ?? 2
        if index >= 0 && index < autoSleepControl.numberOfSegments {
            autoSleepControl.selectedSegmentIndex = index
        }

        let row = UIStackView(arrangedSubviews: [titleLabel, autoSleepControl])
        row.axis = .vertical
        row.spacing = 10
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 12, left: 0, bottom: 14, right: 0)
        return row
    }

    private func makeValueRow(title: String, value: String) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15)
        titleLabel.textColor = .white
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)

        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = .systemFont(ofSize: 14)
        valueLabel.textColor = Palette.secondaryText
        valueLabel.textAlignment = .right

        let row = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return row
    }

    private func makeParagraphRow(_ text: String) -> UIView {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 13)
        label.textColor = Palette.secondaryText

        let wrapper = UIView()
        wrapper.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            label.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -14)
        ])
        return wrapper
    }

    /// 1 像素线宽
    private var hairline: CGFloat {
        return 1.0 / max(UIScreen.main.scale, 1.0)
    }

    // MARK: - 交互

    @objc private func sensitivityValueChanged(_ sender: UISlider) {
        // 只保留一位小数，避免浮点误差写进设置
        let rounded = (Double(sender.value) * 10.0).rounded() / 10.0
        settings.sensitivity = rounded
        sensitivityValueLabel.text = String(format: "%.1f×", rounded)
        notifyChanged()
    }

    @objc private func naturalScrollChanged(_ sender: UISwitch) {
        settings.naturalScroll = sender.isOn
        notifyChanged()
    }

    @objc private func hapticsChanged(_ sender: UISwitch) {
        settings.haptics = sender.isOn
        if sender.isOn {
            Haptics.tap()
        }
        notifyChanged()
    }

    @objc private func singleTapClickChanged(_ sender: UISwitch) {
        settings.singleTapClick = sender.isOn
        notifyChanged()
    }

    @objc private func swapHalvesChanged(_ sender: UISwitch) {
        settings.swapHalves = sender.isOn
        notifyChanged()
    }

    @objc private func keepScreenAwakeChanged(_ sender: UISwitch) {
        settings.keepScreenAwake = sender.isOn
        Haptics.tap()
        notifyChanged()
    }

    @objc private func autoSleepValueChanged(_ sender: UISegmentedControl) {
        let index = sender.selectedSegmentIndex
        guard index >= 0, index < AppSettings.autoSleepOptions.count else { return }
        settings.autoSleepSeconds = AppSettings.autoSleepOptions[index]
        notifyChanged()
    }

    @objc private func closeTapped() {
        // 关闭时再同步一次，确保主界面拿到最终值
        onSettingsChanged?()
        dismiss(animated: true, completion: nil)
    }

    private func notifyChanged() {
        onSettingsChanged?()
    }
}
