//
//  ImportReviewViewController.swift
//  Finova
//

import UIKit

final class ImportReviewViewController: UIViewController {

    private let contentView: ImportReviewView
    let viewModel: ImportReviewViewModel
    weak var flowDelegate: ImportFlowDelegate?
    /// "2 of 3" when several files were picked together. Set before the screen loads.
    var queuePosition: (current: Int, total: Int)?

    private var sections: [ImportReviewSection] = []

    init(
        contentView: ImportReviewView,
        viewModel: ImportReviewViewModel,
        flowDelegate: ImportFlowDelegate?
    ) {
        self.contentView = contentView
        self.viewModel = viewModel
        self.flowDelegate = flowDelegate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() { view = contentView }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = queuePosition.map {
            String(format: "import.review.title.queue".localized, $0.current, $0.total)
        } ?? "import.review.title".localized
        navigationItem.hidesBackButton = true

        contentView.delegate = self
        contentView.tableView.dataSource = self
        contentView.tableView.delegate = self
        contentView.tableView.register(ImportRowCell.self, forCellReuseIdentifier: ImportRowCell.identifier)
        contentView.tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.plainCell)

        bindViewModel()
        reload()

        // Started only now that the diff is on screen and complete. Nothing waits on it, and it
        // patches in one atomic update rather than mutating rows under the user's finger.
        viewModel.refineCategoriesInBackground(existing: TransactionRepository().fetchAllTransactions())
    }

    private static let plainCell = "ImportReviewPlainCell"

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        showImportNavigationBar(animated: animated)
        // Back from "Create card": the new card may match the printed digits.
        viewModel.refreshCards()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hideImportNavigationBarIfLeaving(animated: animated)
    }

    private func bindViewModel() {
        viewModel.onPlanUpdated = { [weak self] in self?.reload() }

        viewModel.onApplyProgress = { [weak self] done, total in
            self?.contentView.setState(.applying(done: done, total: total))
        }

        viewModel.onApplyFinished = { [weak self] batch in
            guard let self else { return }
            let newest = self.viewModel.newestIncludedDate
            // A single-button acknowledgement, so not `showConfirmation` — there is nothing to
            // cancel once the rows are written.
            let alert = UIAlertController(
                title: "import.done.title".localized,
                message: String(format: "import.done.message".localized, batch.rowsAddedFromFile),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default) { _ in
                self.flowDelegate?.didFinishImport(showingMonthOf: newest)
            })
            self.present(alert, animated: true)
        }

        viewModel.onError = { [weak self] message in
            self?.contentView.setState(.failed(message))
        }
    }

    private var shownStep: ImportReviewStep?

    private func reload() {
        sections = viewModel.sections
        let step = viewModel.step
        contentView.tableView.tableHeaderView = step == .cards ? makeCardChips() : nil
        contentView.tableView.reloadData()
        if shownStep != step {
            shownStep = step
            contentView.tableView.setContentOffset(.zero, animated: false)
        }
        contentView.setStep(
            number: viewModel.stepNumber, of: viewModel.steps.count,
            title: step.titleKey.localized, hint: (step.titleKey + ".hint").localized)
        contentView.setButtons(
            primary: viewModel.isFinalStep ? "import.review.apply".localized : "import.step.next".localized,
            isApply: viewModel.isFinalStep,
            secondary: viewModel.isFirstStep ? "import.review.cancel".localized : "import.step.back".localized,
            isCancel: viewModel.isFirstStep)
        // Totals banner and sign question belong to the rows: show them only where rows are.
        contentView.setReconciliation(step == .transactions ? viewModel.reconciliation : nil)
        guard !viewModel.isApplying else { return }
        let summary: String
        if step == .cards, let card = viewModel.card(id: viewModel.activeCardId) {
            summary = String(format: "import.step.cards.count".localized, viewModel.activeCardCount, card.name)
        } else {
            summary = viewModel.summary
        }
        contentView.setState(.reviewing(
            summary: summary,
            net: step == .cards ? nil : viewModel.netTotal,
            canApply: viewModel.isFinalStep ? viewModel.canApply : true,
            warning: step == .transactions || step == .final ? viewModel.warningMessage : nil,
            needsSignDecision: step == .transactions && !viewModel.plan.undecidedRows.isEmpty))
    }

    // MARK: - Card chips

    /// One chip per card, then "+ New card". The chip picked is the card a row tap puts rows on.
    private func makeCardChips() -> UIView {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = Metrics.spacing2
        stack.translatesAutoresizingMaskIntoConstraints = false
        for card in viewModel.cards {
            guard let id = card.id else { continue }
            let picked = id == viewModel.activeCardId
            stack.addArrangedSubview(chip(
                title: "\(card.name) •••• \(card.lastFourDigits)" + Self.wallet(ofCard: id), symbol: picked ? "checkmark" : "creditcard",
                picked: picked) { [weak self] in self?.viewModel.setActiveCard(id) })
        }
        stack.addArrangedSubview(chip(
            title: "import.step.cards.new".localized, symbol: "plus", picked: false, dashed: true
        ) { [weak self] in self?.flowDelegate?.navigateToAddCreditCardFromImport() })

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let container = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 64))
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor, constant: Metrics.spacing2),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 44),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        return container
    }

    private func chip(
        title: String, symbol: String, picked: Bool, dashed: Bool = false, action: @escaping () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = Metrics.spacing1
        config.cornerStyle = .capsule
        config.baseBackgroundColor = picked ? Colors.accentFill : Colors.gray100
        config.baseForegroundColor = picked ? Colors.textOnColor : (dashed ? Colors.mainMagenta : Colors.gray700)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var out = $0; out.font = Fonts.textSMBold.font; return out
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.layer.cornerRadius = 22
        button.layer.borderWidth = picked ? 0 : 1
        button.dynamicBorderColor = (dashed ? Colors.mainMagenta : Colors.gray300)
        button.accessibilityTraits.insert(picked ? .selected : [])
        return button
    }
}

// MARK: - ImportReviewViewDelegate

extension ImportReviewViewController: ImportReviewViewDelegate {

    func didTapApply() {
        // Subscriptions (2.0): PDF import is Plus only.
        guard Entitlements.shared.requirePlus(
            .pdfImport, allowed: Entitlements.shared.canStartPDFImport(), from: self) else { return }
        let resolved = viewModel.plan.resolve(with: viewModel.overrides)
        showConfirmation(
            title: "import.confirm.title".localized,
            message: String(format: "import.confirm.message".localized, resolved.rows.count),
            okTitle: "import.confirm.ok".localized,
            onOk: { [weak self] in self?.viewModel.apply() })
    }

    func didTapCancel() {
        // Nothing has been written yet, but the user has done real work laying out the diff.
        showConfirmation(
            title: "import.discard.title".localized,
            message: "import.discard.message".localized,
            okTitle: "import.discard.ok".localized,
            onOk: { [weak self] in self?.flowDelegate?.dismissImport() })
    }

    func didTapNext() { viewModel.goNext() }

    func didTapBack() { viewModel.goBack() }

    func didTapResolveSigns(asWritten: Bool) {
        viewModel.resolveAllSigns(asWritten: asWritten)
    }
}

// MARK: - Table view

extension ImportReviewViewController: UITableViewDataSource, UITableViewDelegate {

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let kind = sections[section].kind
        if kind.isSummary { return viewModel.summaryLines.count }
        return kind.isCard || kind.isBank ? 1 : sections[section].count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let item = sections[section]
        return item.kind.isCard || item.kind.isBank || item.kind.isSummary
            ? item.title : "\(item.title) (\(item.count))"
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let item = sections[section]
        if item.kind.isBank { return viewModel.bankNote }
        if item.kind.isCard { return viewModel.cardNote }
        return item.mismatchedCheck == nil ? item.footer : nil
    }

    /// A card section whose subtotal does not match gets the amber note, as the totals banner does.
    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard sections[section].mismatchedCheck != nil, let text = sections[section].footer else { return nil }
        let container = UIView()
        let box = UIView()
        box.backgroundColor = Colors.warningAmber.withAlphaComponent(0.12)
        box.layer.cornerRadius = CornerRadius.large
        box.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = text
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(box)
        box.addSubview(label)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: container.topAnchor, constant: Metrics.spacing2),
            box.leadingAnchor.constraint(equalTo: container.layoutMarginsGuide.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: container.layoutMarginsGuide.trailingAnchor),
            box.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Metrics.spacing2),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: Metrics.spacing2),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: Metrics.spacing3),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -Metrics.spacing3),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -Metrics.spacing2),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = sections[indexPath.section]
        if item.kind.isBank { return bankCell(tableView, indexPath) }
        if item.kind.isCard { return cardCell(tableView, indexPath) }
        if item.kind.isNotOnBill { return ledgerCell(tableView, indexPath, item.ledgerRows[indexPath.row]) }
        if item.kind.isSummary { return summaryCell(tableView, indexPath, viewModel.summaryLines[indexPath.row]) }
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: ImportRowCell.identifier, for: indexPath) as? ImportRowCell else {
            return UITableViewCell()
        }
        let row = sections[indexPath.section].rows[indexPath.row]
        cell.configure(
            row: row,
            title: viewModel.title(for: row),
            category: viewModel.category(for: row),
            isIncluded: viewModel.isIncluded(row),
            installment: viewModel.installment(for: row),
            mark: item.kind.isCardStep ? .card(name: viewModel.card(id: viewModel.cardId(for: row))?.name) : .include,
            chosenType: viewModel.chosenType(for: row))

        let onCards = item.kind.isCardStep
        cell.onToggleInclusion = { [weak self] in
            onCards ? self?.viewModel.toggleCard(for: row) : self?.viewModel.toggleInclusion(of: row)
        }
        cell.onTapCategory = { [weak self] in self?.presentCategoryPicker(for: row) }
        return cell
    }

    /// Final step: where a group of rows goes. Tap to go back to the step that sets it.
    private func summaryCell(_ tableView: UITableView, _ indexPath: IndexPath, _ line: ImportSummaryLine) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.plainCell, for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        content.text = line.title
        content.textProperties.font = Fonts.titleSM.font
        content.textProperties.color = Colors.gray700
        content.secondaryText = [line.detail, line.amount.map { ($0 >= 0 ? "+" : "-") + abs($0).currencyString }]
            .compactMap { $0 }.joined(separator: "  ")
        content.secondaryTextProperties.font = Fonts.textXS.font
        content.secondaryTextProperties.color = Colors.gray500
        content.prefersSideBySideTextAndSecondaryText = false
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default
        return cell
    }

    private func cardCell(_ tableView: UITableView, _ indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.plainCell, for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        content.text = viewModel.cardRowText
        content.textProperties.font = Fonts.titleSM.font
        content.textProperties.color = viewModel.chosenCard == nil ? Colors.accentText : Colors.gray700
        content.image = UIImage(systemName: "creditcard")
        content.imageProperties.tintColor = Colors.gray500
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default
        return cell
    }

    private func bankCell(_ tableView: UITableView, _ indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.plainCell, for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        content.text = viewModel.bankRowText
        content.textProperties.font = Fonts.titleSM.font
        content.textProperties.color = viewModel.bankIsUnknown ? Colors.accentText : Colors.gray700
        content.image = UIImage(systemName: "building.columns")
        content.imageProperties.tintColor = Colors.gray500
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default
        return cell
    }

    private func presentBankPicker() {
        let sheet = UIAlertController(
            title: "import.review.bank.pickerTitle".localized, message: nil, preferredStyle: .actionSheet)
        for bank in viewModel.banks {
            sheet.addAction(UIAlertAction(title: bank.name, style: .default) { [weak self] _ in
                self?.viewModel.chooseBank(bank.id)
            })
        }
        sheet.addAction(UIAlertAction(title: "import.review.bank.other".localized, style: .default) { [weak self] _ in
            self?.viewModel.chooseBank(StatementBank.unknownId)
        })
        sheet.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        presentAsSheetIfNeeded(sheet)
    }

    /// A Finova row the bank bill does not list. Read-only: no checkbox, never deleted.
    private func ledgerCell(_ tableView: UITableView, _ indexPath: IndexPath, _ row: Transaction) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.plainCell, for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.textProperties.font = Fonts.titleSM.font
        content.textProperties.color = Colors.gray500
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        content.secondaryText = formatter.string(from: row.date) + " · " + (row.type == .income ? "+" : "-") + row.amount.currencyString
        content.secondaryTextProperties.font = Fonts.textXS.font
        content.secondaryTextProperties.color = Colors.gray500
        cell.contentConfiguration = content
        cell.accessoryType = .none
        cell.selectionStyle = .none
        return cell
    }

    /// " · Nubank": the purchases go to the card's wallet.
    private static func wallet(ofCard id: Int) -> String {
        WalletService.shared.accountName(ofCard: id).map { " · " + $0 } ?? ""
    }

    private func presentCardPicker() {
        let sheet = UIAlertController(
            title: "import.review.card.pickerTitle".localized, message: nil, preferredStyle: .actionSheet)
        for card in viewModel.cards {
            guard let id = card.id else { continue }
            sheet.addAction(UIAlertAction(
                title: String(format: "import.review.card.value".localized, card.name, card.lastFourDigits) + Self.wallet(ofCard: id),
                style: .default) { [weak self] _ in self?.viewModel.chooseCard(.card(id: id)) })
        }
        sheet.addAction(UIAlertAction(title: "import.review.card.create".localized, style: .default) { [weak self] _ in
            self?.flowDelegate?.navigateToAddCreditCardFromImport()
        })
        sheet.addAction(UIAlertAction(title: "import.review.card.noCard".localized, style: .default) { [weak self] _ in
            self?.viewModel.chooseCard(.none)
        })
        sheet.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        presentAsSheetIfNeeded(sheet)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = sections[indexPath.section]
        if item.kind.isBank { return presentBankPicker() }
        if item.kind.isCard { return presentCardPicker() }
        if item.kind.isSummary { return viewModel.go(to: viewModel.summaryLines[indexPath.row].step) }
        guard !item.kind.isNotOnBill else { return }
        let row = item.rows[indexPath.row]
        guard !row.disposition.isFailure else { return }
        if item.kind.isCardStep {
            guard viewModel.activeCardId != nil else {
                return flowDelegate?.navigateToAddCreditCardFromImport() ?? ()
            }
            return viewModel.toggleCard(for: row)
        }

        switch row.disposition {
        case .needsDecision(.ambiguousSign), .needsDecision(.debitAndCreditBothSet):
            // B20: a row with both columns filled is settled the same way — the user picks the
            // direction.
            presentSignPicker(for: row)
            return
        default:
            break
        }
        // The whole row is the tap target. Rename is in the long-press menu.
        viewModel.toggleInclusion(of: row)
    }

    func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let item = sections[indexPath.section]
        guard viewModel.step == .transactions, !item.kind.isCard, !item.kind.isBank, !item.kind.isNotOnBill,
              indexPath.row < item.rows.count else { return nil }
        let row = item.rows[indexPath.row]
        guard !row.disposition.isFailure else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "import.review.edit.title".localized, image: UIImage(systemName: "pencil")) { _ in
                    self?.presentRowEditor(for: row)
                },
                UIAction(title: "import.review.edit.category".localized, image: UIImage(systemName: "tag")) { _ in
                    self?.presentCategoryPicker(for: row)
                },
            ])
        })
    }

    // MARK: - Editors

    private func presentCategoryPicker(for row: ImportRow) {
        // The same sheet as every category field: own categories first, "New category…" on top.
        CategoryPickerViewController.present(
            from: self, candidates: CategoryCatalog.shared.pickable(excluding: [.creditCard]),
            selected: viewModel.category(for: row)
        ) { [weak self] category, _ in
            self?.viewModel.setCategory(category, for: row)
        }
    }

    private func presentSignPicker(for row: ImportRow) {
        let sheet = UIAlertController(
            title: viewModel.title(for: row),
            message: "import.review.signPrompt".localized,
            preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(
            title: "transactionType.income".localized, style: .default) { [weak self] _ in
                self?.viewModel.setType(.income, for: row)
            })
        sheet.addAction(UIAlertAction(
            title: "transactionType.expense".localized, style: .default) { [weak self] _ in
                self?.viewModel.setType(.expense, for: row)
            })
        sheet.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        presentAsSheetIfNeeded(sheet)
    }

    private func presentRowEditor(for row: ImportRow) {
        let alert = UIAlertController(
            title: "import.review.edit.title".localized, message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.text = self?.title(forEditing: row)
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default) { [weak self] _ in
            guard let text = alert.textFields?.first?.text else { return }
            self?.viewModel.setTitle(text, for: row)
        })
        present(alert, animated: true)
    }

    private func title(forEditing row: ImportRow) -> String { viewModel.title(for: row) }

    /// Action sheets need an anchor on iPad or they crash on presentation.
    private func presentAsSheetIfNeeded(_ alert: UIAlertController) {
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(
                x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        present(alert, animated: true)
    }
}
