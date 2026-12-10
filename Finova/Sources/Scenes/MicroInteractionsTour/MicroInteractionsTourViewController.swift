//
//  MicroInteractionsTourViewController.swift
//  Finova
//
//  Internal builds only (see `InternalBuild`). Walks through every micro interaction one page at a
//  time: what it is, where the app uses it, the real component to touch, and "Play again".
//

import SwiftUI
import UIKit

final class MicroInteractionsTourViewController: UIViewController {

    static func present(from presenter: UIViewController) {
        let nav = UINavigationController(rootViewController: MicroInteractionsTourViewController())
        nav.view.tintColor = Colors.mainMagenta
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(nav, animated: true)
    }

    private let items = MicroInteractionCatalog.items
    private var index = 0
    private var stage: DemoStage?
    /// Bumped on every page change and replay, so delayed steps of an old demo stop.
    private var playToken = 0

    // MARK: Views

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let progressLabel = MicroInteractionsTourViewController.label(Fonts.titleXS, Colors.gray500)
    private let titleLabel = MicroInteractionsTourViewController.label(Fonts.titleLG, Colors.gray700)
    private let descriptionLabel = MicroInteractionsTourViewController.label(Fonts.textSM, Colors.gray600)
    private let whereLabel = MicroInteractionsTourViewController.label(Fonts.textSMBold, Colors.gray700)
    private let hapticLabel = MicroInteractionsTourViewController.label(Fonts.textXS, Colors.gray500)
    private let demoCard = UIView()
    private let playButton = Button(variant: .outlined, label: "microTour.playAgain".localized)
    private let backButton = Button(variant: .outlined, label: "microTour.back".localized)
    private let nextButton = Button(label: "microTour.next".localized)

    private static func label(_ font: Fonts, _ color: UIColor) -> UILabel {
        let label = UILabel()
        label.font = font.font
        label.textColor = color
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "microTour.title".localized
        view.backgroundColor = Colors.gray200
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        layout()
        playButton.addAction(UIAction { [weak self] _ in self?.play() }, for: .touchUpInside)
        backButton.addAction(UIAction { [weak self] _ in self?.go(by: -1) }, for: .touchUpInside)
        nextButton.addAction(UIAction { [weak self] _ in self?.go(by: 1) }, for: .touchUpInside)
        show(index: 0)
    }

    private func layout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        contentStack.axis = .vertical
        contentStack.spacing = Metrics.spacing3
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        demoCard.layer.cornerRadius = CornerRadius.extraLarge
        demoCard.clipsToBounds = false
        demoCard.translatesAutoresizingMaskIntoConstraints = false

        [progressLabel, titleLabel, descriptionLabel, whereLabel, hapticLabel].forEach(contentStack.addArrangedSubview)
        contentStack.setCustomSpacing(Metrics.spacing1, after: progressLabel)
        contentStack.setCustomSpacing(Metrics.spacing1, after: whereLabel)
        contentStack.setCustomSpacing(Metrics.spacing5, after: hapticLabel)
        contentStack.addArrangedSubview(demoCard)
        contentStack.setCustomSpacing(Metrics.spacing4, after: demoCard)
        contentStack.addArrangedSubview(playButton)

        let navRow = UIStackView(arrangedSubviews: [backButton, nextButton])
        navRow.axis = .horizontal
        navRow.spacing = Metrics.spacing3
        navRow.distribution = .fillEqually
        navRow.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        view.addSubview(navRow)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: navRow.topAnchor, constant: -Metrics.spacing3),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing5),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing5),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),

            demoCard.heightAnchor.constraint(equalToConstant: 200),

            navRow.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Metrics.spacing5),
            navRow.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Metrics.spacing5),
            navRow.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -Metrics.spacing3),
        ])
    }

    // MARK: Paging

    private func go(by step: Int) {
        let target = index + step
        guard items.indices.contains(target) else {
            if step > 0 { dismiss(animated: true) }
            return
        }
        show(index: target)
    }

    private func show(index newIndex: Int) {
        index = newIndex
        playToken += 1
        stage?.tearDown()
        let item = items[index]

        progressLabel.text = String(format: "microTour.progress".localized, index + 1, items.count)
        titleLabel.text = item.titleKey.localized
        var description = item.descriptionKey.localized
        if item.existedBefore { description += "\n" + "microTour.existed".localized }
        descriptionLabel.text = description
        whereLabel.text = String(format: "microTour.where.format".localized, item.whereKey.localized)
        hapticLabel.text = String(
            format: "microTour.vibration.format".localized,
            MicroInteractionCatalog.hapticKey(item.haptic).localized)

        backButton.isHidden = index == 0
        nextButton.setTitle(
            (index == items.count - 1 ? "microTour.done" : "microTour.next").localized, for: .normal)

        let stage = makeStage(for: item.demo)
        self.stage = stage
        demoCard.backgroundColor = stage.isDark ? Colors.gray700 : Colors.gray100
        stage.view.translatesAutoresizingMaskIntoConstraints = false
        demoCard.addSubview(stage.view)
        NSLayoutConstraint.activate([
            stage.view.topAnchor.constraint(equalTo: demoCard.topAnchor, constant: Metrics.spacing4),
            stage.view.bottomAnchor.constraint(equalTo: demoCard.bottomAnchor, constant: -Metrics.spacing4),
            stage.view.leadingAnchor.constraint(equalTo: demoCard.leadingAnchor, constant: Metrics.spacing4),
            stage.view.trailingAnchor.constraint(equalTo: demoCard.trailingAnchor, constant: -Metrics.spacing4),
        ])
        scrollView.setContentOffset(.zero, animated: false)
        UIAccessibility.post(notification: .screenChanged, argument: titleLabel)

        // Each page plays its interaction once by itself, so the tour can be watched hands-free.
        after(0.5) { [weak self] in self?.play() }
    }

    private func play() {
        playToken += 1
        stage?.play()
    }

    /// Runs `work` after `delay` unless the page changed or a replay started since.
    private func after(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        let token = playToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.playToken == token else { return }
            work()
        }
    }

    // MARK: Demo stages

    private final class DemoStage {
        let view = UIView()
        var isDark = false
        var play: () -> Void = {}
        var tearDownExtra: () -> Void = {}

        func tearDown() {
            tearDownExtra()
            view.removeFromSuperview()
        }
    }

    private func makeStage(for demo: MicroInteractionItem.Demo) -> DemoStage {
        let stage = DemoStage()
        switch demo {
        case .buttonPress: buildButtonPress(stage)
        case .tabSwitch: buildTabBar(stage, plus: false)
        case .plusButton: buildTabBar(stage, plus: true)
        case .typeChip: buildTypeChip(stage)
        case .modeSegments: buildModeSegments(stage)
        case .hideValues: buildHideValues(stage)
        case .saved: buildSaved(stage)
        case .deleted: buildDeleted(stage)
        case .invalidInput: buildInvalidInput(stage)
        case .moneyRoll: buildMoneyRoll(stage)
        case .chartScrub: buildChartScrub(stage)
        case .daySlider: buildDaySlider(stage)
        case .longPress: buildLongPress(stage)
        }
        return stage
    }

    private func center(_ subview: UIView, in stage: DemoStage, width: CGFloat? = nil) {
        subview.translatesAutoresizingMaskIntoConstraints = false
        stage.view.addSubview(subview)
        var constraints = [
            subview.centerXAnchor.constraint(equalTo: stage.view.centerXAnchor),
            subview.centerYAnchor.constraint(equalTo: stage.view.centerYAnchor),
        ]
        if let width {
            constraints.append(subview.widthAnchor.constraint(equalToConstant: width).withPriority(.defaultHigh))
            constraints.append(subview.widthAnchor.constraint(lessThanOrEqualTo: stage.view.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    private func buildButtonPress(_ stage: DemoStage) {
        let button = Button(label: "microTour.demo.save".localized)
        center(button, in: stage, width: 240)
        stage.play = { [weak self, weak button] in
            button?.microPressDown()
            self?.after(0.18) { button?.microPressUp() }
        }
    }

    private func buildTabBar(_ stage: DemoStage, plus: Bool) {
        let bar = FinovaTabBar.makeMain()
        bar.select(0)
        center(bar, in: stage, width: 320)
        stage.play = { [weak self, weak bar] in
            guard let bar else { return }
            if plus {
                bar.plusButton.sendActions(for: .touchDown)
                self?.after(0.18) { bar.plusButton.sendActions(for: .touchUpInside) }
            } else {
                let next = (bar.selectedIndex + 1) % 4
                bar.allSubviews(of: UIButton.self)
                    .first { $0 !== bar.plusButton && $0.tag == next }?
                    .sendActions(for: .touchUpInside)
            }
        }
    }

    private func buildTypeChip(_ stage: DemoStage) {
        let income = TransactionTypeSelector(transactionType: .income)
        let expense = TransactionTypeSelector(transactionType: .expense)
        let chooser = TypeChipChooser(income: income, expense: expense)
        income.delegate = chooser
        expense.delegate = chooser
        let row = UIStackView(arrangedSubviews: [income, expense])
        row.axis = .horizontal
        row.spacing = Metrics.spacing2
        row.distribution = .fillEqually
        center(row, in: stage, width: 300)
        stage.tearDownExtra = { _ = chooser }  // Keeps the weak delegates alive for the page.
        stage.play = { [weak income, weak expense] in
            guard let income, let expense else { return }
            (income.variant == .selected ? expense : income).simulateTap()
        }
    }

    private final class TypeChipChooser: TransactionTypeSelectorDelegate {
        let income: TransactionTypeSelector
        let expense: TransactionTypeSelector
        init(income: TransactionTypeSelector, expense: TransactionTypeSelector) {
            self.income = income
            self.expense = expense
        }
        func transactionTypeSelectorDidSelect(_ selector: TransactionTypeSelector) {
            selector.variant = .selected
            (selector === income ? expense : income).setSibilingSelected()
        }
    }

    private func buildModeSegments(_ stage: DemoStage) {
        let control = InputSegmentedControl()
        center(control, in: stage, width: 320)
        stage.play = { [weak control] in
            guard let segments = control?.allSubviews(of: UISegmentedControl.self).first else { return }
            segments.selectedSegmentIndex = (segments.selectedSegmentIndex + 1) % segments.numberOfSegments
            segments.sendActions(for: .valueChanged)
        }
    }

    private func buildHideValues(_ stage: DemoStage) {
        let button = HideValuesButton(style: .onHeader)
        // The real button flips the user's real setting; here only its feedback plays.
        button.isUserInteractionEnabled = false
        center(button, in: stage)
        stage.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(replayFromTap)))
        stage.play = { [weak button] in button?.playToggleFeedback() }
    }

    @objc private func replayFromTap() { play() }

    private func buildSaved(_ stage: DemoStage) {
        let button = Button(label: "microTour.demo.save".localized)
        let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        check.tintColor = Colors.mainGreen
        check.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 36, weight: .semibold)
        check.alpha = 0
        let column = UIStackView(arrangedSubviews: [check, button])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = Metrics.spacing4
        button.widthAnchor.constraint(equalToConstant: 240).isActive = true
        center(column, in: stage)
        let run: () -> Void = { [weak self, weak button, weak check] in
            guard let self, let button, let check else { return }
            check.alpha = 0
            button.startLoading()
            self.after(0.5) {
                button.stopLoading()
                Haptics.play(.saved)
                check.alpha = 1
                check.microPop()
                self.after(1.4) { UIView.animate(withDuration: 0.25) { check.alpha = 0 } }
            }
        }
        button.addAction(UIAction { [weak self] _ in
            self?.playToken += 1
            run()
        }, for: .touchUpInside)
        stage.play = run
    }

    private func buildDeleted(_ stage: DemoStage) {
        let row = UIView()
        row.backgroundColor = Colors.gray200
        row.layer.cornerRadius = CornerRadius.large
        let name = UILabel()
        name.text = "microTour.demo.row".localized
        name.font = Fonts.textSMBold.font
        name.textColor = Colors.gray700
        let amount = UILabel()
        amount.text = "-" + 1290.currencyString
        amount.font = Fonts.textSMBold.font
        amount.textColor = Colors.mainRed
        let content = UIStackView(arrangedSubviews: [name, UIView(), amount])
        content.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(content)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 56),
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Metrics.spacing4),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Metrics.spacing4),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        center(row, in: stage, width: 300)
        row.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(replayFromTap)))
        stage.play = { [weak self, weak row] in
            guard let self, let row else { return }
            row.layer.removeAllAnimations()
            row.transform = .identity
            row.alpha = 1
            Haptics.play(.deleted)
            UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseIn) {
                if MotionStyle.current() == .full {
                    row.transform = CGAffineTransform(translationX: -60, y: 0)
                }
                row.alpha = 0
            }
            self.after(1.1) {
                row.transform = .identity
                UIView.animate(withDuration: 0.25) { row.alpha = 1 }
            }
        }
    }

    private func buildInvalidInput(_ stage: DemoStage) {
        let input = Input(type: .normal, placeholder: "microTour.demo.namePlaceholder".localized)
        let save = Button(label: "microTour.demo.save".localized)
        let column = UIStackView(arrangedSubviews: [input, save])
        column.axis = .vertical
        column.spacing = Metrics.spacing3
        center(column, in: stage, width: 280)
        let nudge: () -> Void = { [weak self, weak input] in
            guard let input else { return }
            input.setError(true, nudge: true)
            self?.after(1.6) { input.setError(false) }
        }
        save.addAction(UIAction { [weak self, weak input] _ in
            guard let self, let input else { return }
            self.playToken += 1
            let typed = (input.textField.text ?? "").trimmingCharacters(in: .whitespaces)
            if typed.isEmpty {
                nudge()
            } else {
                input.textField.resignFirstResponder()
                Haptics.play(.saved)
            }
        }, for: .touchUpInside)
        stage.play = { [weak input] in
            input?.textField.text = nil
            input?.textField.resignFirstResponder()
            nudge()
        }
    }

    private func buildMoneyRoll(_ stage: DemoStage) {
        let model = MoneyRollModel()
        let host = UIHostingController(rootView: MoneyRollDemo(model: model))
        host.view.backgroundColor = .clear
        addChild(host)
        center(host.view, in: stage, width: 300)
        host.view.heightAnchor.constraint(equalToConstant: 60).isActive = true
        host.didMove(toParent: self)
        stage.tearDownExtra = { [weak host] in
            host?.willMove(toParent: nil)
            host?.removeFromParent()
        }
        stage.play = { model.step() }
    }

    private func buildChartScrub(_ stage: DemoStage) {
        stage.isDark = true
        let chart = DailyBalanceChartView()
        // A believable month: salary on day 5, spending after, today on the 18th.
        let balances = (1...30).map { day -> Int in
            let base = day < 5 ? 80_000 - day * 6_000 : 520_000 - (day - 5) * 14_000
            return base + (day % 3) * 9_000
        }
        chart.configure(balances: balances, today: 18, selectedDay: 6)
        center(chart, in: stage, width: 320)
        chart.heightAnchor.constraint(equalToConstant: 100).isActive = true
        stage.play = { [weak self, weak chart] in
            guard let self, let chart else { return }
            chart.setSelectedDay(6)
            for (step, day) in (7...24).enumerated() {
                self.after(0.09 * Double(step + 1)) {
                    chart.setSelectedDay(day)
                    Haptics.play(.selection)
                }
            }
        }
    }

    private func buildDaySlider(_ stage: DemoStage) {
        stage.isDark = true
        let slider = DaySlider()
        slider.translatesAutoresizingMaskIntoConstraints = false
        center(slider, in: stage, width: 320)
        slider.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stage.view.layoutIfNeeded()
        slider.configure(currentDay: 10, totalDaysInMonth: 30, currentMonthDay: 18)
        stage.play = { [weak self, weak slider] in
            guard let self, let slider else { return }
            slider.setDay(10, animated: false)
            for (step, day) in (11...18).enumerated() {
                self.after(0.12 * Double(step + 1)) {
                    slider.setDay(day, animated: false)
                    Haptics.play(.selection)
                    if day == 18 { Haptics.play(.tap) }
                }
            }
        }
    }

    private func buildLongPress(_ stage: DemoStage) {
        stage.isDark = true
        let amount = UILabel()
        amount.text = 425_000.currencyString
        amount.font = Fonts.titleLG.font
        amount.textColor = Colors.gray100
        amount.isUserInteractionEnabled = true
        center(amount, in: stage)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        stage.view.addGestureRecognizer(press)
        stage.play = { [weak amount] in
            Haptics.play(.longPress)
            amount?.microPop()
        }
    }

    @objc private func longPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        play()
    }
}

// MARK: - Money roll demo

private final class MoneyRollModel: ObservableObject {
    @Published var value = 248_390
    private var goingUp = true

    func step() {
        value += goingUp ? Int.random(in: 12_000...90_000) : -Int.random(in: 12_000...90_000)
        goingUp.toggle()
    }
}

private struct MoneyRollDemo: View {
    @ObservedObject var model: MoneyRollModel

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            AnimatedNumberLabel(value: model.value, font: Fonts.titleLG.font, color: Colors.gray700)
                .fixedSize()
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Helpers

private extension UIView {
    func allSubviews<T: UIView>(of type: T.Type) -> [T] {
        subviews.flatMap { ($0 as? T).map { [$0] } ?? [] } + subviews.flatMap { $0.allSubviews(of: type) }
    }
}
