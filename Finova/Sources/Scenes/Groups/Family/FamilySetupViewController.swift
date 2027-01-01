//
//  FamilySetupViewController.swift
//  Finova
//
//  Setting up a family group: name, people, a preset per person, limits, ready. Nobody has to accept
//  the invite before the next step. People are photos side by side; the step changes the selected one.
//
//  NOT CONNECTED YET: "Open the group" gives the plan to `onFinish`; no group is created, no invite is
//  sent and nothing is saved.
//

import UIKit

final class FamilySetupViewController: FamilyStackViewController {
    private let store: FamilyStore
    private var step: FamilyPlan.Step
    private var selected: String?
    private let nextButton = Button(label: "family.setup.continue".localized)
    private let progress = RoundedProgressBar()
    private let nameField = Input(placeholder: "family.setup.name.placeholder".localized)
    var onFinish: ((FamilyPlan) -> Void)?

    init(store: FamilyStore, step: FamilyPlan.Step = .name) {
        self.store = store
        self.step = step
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var plan: FamilyPlan { store.plan }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.trackTintColor = Colors.gray300
        progress.heightAnchor.constraint(equalToConstant: 6).isActive = true
        progress.isAccessibilityElement = true

        nameField.text = plan.name
        nameField.textField.autocapitalizationType = .words
        nameField.textField.returnKeyType = .done
        nameField.textField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.store.update { $0.name = self.nameField.text ?? "" }
            self.updateButton()
        }, for: .editingChanged)
        nameField.textField.addAction(UIAction { [weak self] _ in
            self?.nameField.textField.resignFirstResponder()
        }, for: .editingDidEndOnExit)

        carousel.onSelect = { [weak self] id in
            self?.selected = id
            self?.refresh()
        }
        carousel.onAdd = { [weak self] in self?.addPerson() }
        nextButton.addAction(UIAction { [weak self] _ in self?.goNext() }, for: .touchUpInside)
        bottom.addArrangedSubview(nextButton)
        refresh()
    }

    // MARK: - Steps

    private func goNext() {
        view.endEditing(true)
        guard plan.canContinue(from: step) else { return }
        guard let next = plan.next(after: step) else {
            onFinish?(plan)
            return
        }
        go(to: next)
    }

    private func go(to next: FamilyPlan.Step) {
        step = next
        selected = people.first { !isDone($0) }?.id ?? people.first?.id
        refresh(scrollToTop: true)
        UIAccessibility.post(notification: .screenChanged, argument: title)
    }

    /// Who the carousel shows in this step.
    private var people: [FamilyPerson] {
        switch step {
        case .name: return []
        case .people, .ready: return plan.people
        case .presets: return plan.invited
        case .limits: return plan.limited
        }
    }

    private func isDone(_ person: FamilyPerson) -> Bool {
        switch step {
        case .presets: return person.access != nil
        case .limits: return person.access?.totalLimit != nil
        default: return false
        }
    }

    private func caption(_ person: FamilyPerson) -> String {
        if person.isOwner { return "family.people.you".localized }
        if step == .people { return "family.people.invited".localized }
        return FamilyUI.presetName(person.access)
    }

    private func refresh(scrollToTop: Bool = false) {
        if selected == nil || !people.contains(where: { $0.id == selected }) { selected = people.first?.id }
        title = "family.setup.\(step).title".localized
        let back = plan.previous(before: step)
        navigationItem.leftBarButtonItem = back == nil ? nil : UIBarButtonItem(
            image: UIImage(systemName: "chevron.left"),
            primaryAction: UIAction { [weak self] _ in back.map { self?.go(to: $0) } })
        navigationItem.leftBarButtonItem?.accessibilityLabel = "family.setup.back".localized

        let steps = FamilyPlan.Step.allCases.count
        progress.setProgress(Float(step.rawValue + 1) / Float(steps), animated: view.window != nil)
        progress.accessibilityLabel = "family.setup.progress".localized(step.rawValue + 1, steps)

        carousel.isHidden = step == .name
        carousel.configure(FamilyUI.items(people, store: store, caption: caption, done: isDone),
                           selected: step == .ready || step == .people ? nil : selected)
        show([progress, FamilyUI.label("family.setup.\(step).message".localized, Fonts.textSM, Colors.gray500)] + content(),
             scrollToTop: scrollToTop)
        updateButton()
    }

    private func updateButton() {
        nextButton.label = (step == .ready ? "family.setup.open" : "family.setup.continue").localized
        nextButton.setTitle(nextButton.label, for: .normal)
        nextButton.variant = plan.canContinue(from: step) ? .base : .outlinedDisabled
    }

    private func content() -> [UIView] {
        switch step {
        case .name:
            return [GroupsUI.headerLabel("family.setup.name.label".localized), nameField,
                    FamilyUI.note("family.setup.name.note".localized, symbol: "lock.fill",
                                  color: Colors.accentText, background: Colors.lowMagenta)]
        case .people: return peopleContent()
        case .presets: return selectedPerson.map(presetContent) ?? []
        case .limits: return selectedPerson.map(limitContent) ?? []
        case .ready: return readyContent()
        }
    }

    private var selectedPerson: FamilyPerson? { selected.flatMap(plan.person) }

    // MARK: - People

    private func peopleContent() -> [UIView] {
        guard !plan.invited.isEmpty else {
            return [FamilyUI.note("family.setup.people.empty".localized, symbol: "person.badge.plus",
                                  color: Colors.accentText, background: Colors.lowMagenta)]
        }
        let rows = plan.invited.map { person -> UIView in
            let texts = UIStackView(axis: .vertical, spacing: 2, arrangedSubviews: [
                FamilyUI.label(person.name, Fonts.textSMBold), FamilyUI.label(person.email, Fonts.textXS, Colors.gray500)])
            let remove = UIButton(type: .system)
            remove.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            remove.tintColor = Colors.controlMuted
            remove.accessibilityLabel = "family.people.remove".localized(person.name)
            remove.addAction(UIAction { [weak self] _ in
                self?.store.update { $0.remove(person.id) }
                self?.refresh()
            }, for: .touchUpInside)
            NSLayoutConstraint.activate([
                remove.widthAnchor.constraint(equalToConstant: 44),
                remove.heightAnchor.constraint(equalToConstant: 44),
            ])
            return FamilyUI.padded([UIStackView(axis: .horizontal, spacing: Metrics.spacing3, alignment: .center,
                                                arrangedSubviews: [texts, remove])])
        }
        return [FamilyUI.card(rows)]
    }

    private func addPerson() {
        view.endEditing(true)
        let add = FamilyAddPersonViewController { [weak self] name, email in
            guard let self else { return }
            var plan = self.plan
            try plan.invite(name: name, email: email)
            self.store.update { $0 = plan }
            self.refresh()
        }
        present(GroupsUI.sheet(add, medium: true), animated: true)
    }

    // MARK: - Presets

    private func presetContent(_ person: FamilyPerson) -> [UIView] {
        [FamilyUI.label("family.setup.presets.question".localized(person.firstName), Fonts.titleMD)]
            + FamilyPreset.allCases.map { preset in
                FamilyPresetCard(preset: preset, isSelected: person.access?.preset == preset) { [weak self] in
                    self?.store.update { $0.setPreset(preset, for: person.id) }
                    self?.refresh()
                }
            }
    }

    // MARK: - Limits

    private func limitContent(_ person: FamilyPerson) -> [UIView] {
        guard person.access != nil else { return [] }
        let total = FamilyUI.label("", Fonts.titleMD)
        func showTotal() {
            let amount = (plan.person(person.id)?.access?.totalLimit ?? 0).currencyString(in: plan.currency)
            total.text = "family.limits.total".localized(person.firstName, amount)
        }
        showTotal()
        let editor = FamilySharesEditor(store: store, personId: person.id) { [weak self] in
            showTotal()
            self?.refreshCarousel()
        }
        return [total, editor, FamilyUI.label("family.limits.note".localized(person.firstName), Fonts.textXS, Colors.gray500)]
    }

    /// Only the photos: the amount being typed keeps its keyboard.
    private func refreshCarousel() {
        carousel.configure(FamilyUI.items(people, store: store, caption: caption, done: isDone), selected: selected)
    }

    // MARK: - Ready

    private func readyContent() -> [UIView] {
        let rows = plan.invited.map { person -> UIView in
            let detail: String
            if person.access == nil {
                detail = "family.ready.notChosen".localized
            } else if let limit = person.access?.totalLimit {
                detail = "family.ready.limit".localized(FamilyUI.presetName(person.access), limit.currencyString(in: plan.currency))
            } else {
                detail = FamilyUI.presetName(person.access)
            }
            return FamilyUI.padded([FamilyUI.label(person.name, Fonts.textSMBold),
                                    FamilyUI.label(detail, Fonts.textXS, Colors.gray500)], spacing: 2)
        }
        let note = FamilyUI.note("family.ready.note".localized, symbol: "checkmark.circle.fill",
                                 color: Colors.mainGreen, background: Colors.lightGreen)
        return rows.isEmpty ? [note] : [FamilyUI.card(rows), note]
    }
}

/// One preset to pick: icon, name, one sentence.
final class FamilyPresetCard: UIControl {
    init(preset: FamilyPreset, isSelected: Bool, onTap: @escaping () -> Void) {
        super.init(frame: .zero)
        let icon = UIImageView(image: UIImage(systemName: preset.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)))
        icon.tintColor = Colors.iconAccent
        icon.contentMode = .center
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: Metrics.spacing8).isActive = true
        let texts = UIStackView(axis: .vertical, spacing: 2, arrangedSubviews: [
            FamilyUI.label(preset.title, Fonts.titleMD), FamilyUI.label(preset.detail, Fonts.textSM, Colors.gray500)])
        let check = UIImageView(image: UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle"))
        check.tintColor = isSelected ? Colors.mainMagenta : Colors.controlMuted
        check.setContentHuggingPriority(.required, for: .horizontal)
        check.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = FamilyUI.padded([UIStackView(axis: .horizontal, spacing: Metrics.spacing3, alignment: .center,
                                               arrangedSubviews: [icon, texts, check])])
        row.isUserInteractionEnabled = false
        addSubview(row)
        row.pinToSuperview()
        backgroundColor = isSelected ? Colors.lowMagenta : GroupsUI.cardRow
        layer.cornerRadius = CornerRadius.extraLarge
        layer.borderWidth = isSelected ? 2 : 1
        dynamicBorderColor = isSelected ? Colors.mainMagenta : Colors.gray300
        isAccessibilityElement = true
        accessibilityLabel = "\(preset.title). \(preset.detail)"
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        addAction(UIAction { _ in
            UISelectionFeedbackGenerator().selectionChanged()
            onTap()
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Name and e-mail of one person to invite.
final class FamilyAddPersonViewController: FamilyStackViewController {
    private let nameField = Input(placeholder: "family.add.name".localized)
    private let emailField = Input(type: .email, placeholder: "family.add.email".localized)
    private let errorLabel = FamilyUI.label("", Fonts.textSM, Colors.mainRed)
    private let addButton = Button(label: "family.add.button".localized)
    private let onAdd: (String, String) throws -> Void

    init(onAdd: @escaping (String, String) throws -> Void) {
        self.onAdd = onAdd
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "family.add.title".localized
        carousel.isHidden = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        nameField.textField.autocapitalizationType = .words
        emailField.textField.keyboardType = .emailAddress
        errorLabel.isHidden = true
        addButton.addAction(UIAction { [weak self] _ in self?.add() }, for: .touchUpInside)
        bottom.addArrangedSubview(addButton)
        show([nameField, emailField, errorLabel, FamilyUI.label("family.add.note".localized, Fonts.textXS, Colors.gray500)])
    }

    private func add() {
        do {
            try onAdd(nameField.text ?? "", emailField.text ?? "")
            dismiss(animated: true)
        } catch {
            let problem = error as? FamilyPlan.AddError ?? .badEmail
            nameField.setError(problem == .noName, nudge: problem == .noName)
            emailField.setError(problem != .noName, nudge: problem != .noName)
            errorLabel.text = "family.add.error.\(problem)".localized
            errorLabel.isHidden = false
            UIAccessibility.post(notification: .announcement, argument: errorLabel.text)
        }
    }
}
