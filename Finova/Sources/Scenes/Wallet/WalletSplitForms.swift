//
//  WalletSplitForms.swift
//  Finova
//
//  "Dividir entre carteiras": the sheet that lists the parts of an income, and the form of one part.
//  The form edits parts in memory; the add-transaction form saves them with the income.
//

import UIKit

/// The parts of one income. The first row is the account the income was added to and holds
/// "o restante" (live, not editable).
final class SplitIncomeViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let income: SplitIncome
  private var parts: [IncomeSplitPart]
  private let onDone: ([IncomeSplitPart]) -> Void

  init(income: SplitIncome, parts: [IncomeSplitPart], onDone: @escaping ([IncomeSplitPart]) -> Void) {
    self.income = income
    self.parts = parts
    self.onDone = onDone
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = "wallet.split.title".localized
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.split.done".localized, for: .normal)
    reload()
  }

  static func remainder(of income: SplitIncome, parts: [IncomeSplitPart]) -> Int {
    income.sourceMinor - parts.reduce(0) { $0 + $1.sourceMinor }
  }

  private func reload() {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let rest = Self.remainder(of: income, parts: parts)
    var rows: [UIView] = [WalletViews.row(
      icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: service.mainCurrency)),
      title: "wallet.balances.main".localized, subtitle: "wallet.split.rest".localized,
      amount: WalletText.money(rest, income.currency), amountColor: rest < 0 ? Colors.mainRed : Colors.gray700)]
    for (i, part) in parts.enumerated() {
      guard let wallet = service.wallet(uuid: part.walletUuid) else { continue }
      let q = service.quote(part, income: income)
      let arrives = q.map { "→ " + WalletText.money($0.receivedMinor, wallet.currency) }
      rows.append(WalletViews.row(
        icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: wallet.currency)),
        title: wallet.name, subtitle: arrives,
        amount: WalletText.money(part.sourceMinor, income.currency), chevron: true,
        action: { [weak self] in self?.editPart(at: i) }))
    }
    stack.addArrangedSubview(WalletViews.listCard(title: "wallet.split.parts".localized, count: parts.count, rows: rows))
    if rest < 0 {
      stack.addArrangedSubview(WalletViews.label("wallet.split.overTotal".localized, Fonts.textXS, Colors.mainRed, lines: 0))
    }
    stack.addArrangedSubview(WalletViews.ghostButton("wallet.split.addPart".localized, target: self, action: #selector(addPart)))
    saveButton.isEnabled = rest >= 0
    saveButton.alpha = rest >= 0 ? 1 : 0.5
  }

  @objc private func addPart() {
    let others = parts.reduce(0) { $0 + $1.sourceMinor }
    let form = SplitPartViewController(income: income, part: nil, available: income.sourceMinor - others) { [weak self] result in
      if let result { self?.parts.append(result) }
      self?.reload()
    }
    navigationController?.pushViewController(form, animated: true)
  }

  private func editPart(at index: Int) {
    guard parts.indices.contains(index) else { return }
    let others = parts.enumerated().filter { $0.offset != index }.reduce(0) { $0 + $1.element.sourceMinor }
    let form = SplitPartViewController(income: income, part: parts[index], available: income.sourceMinor - others) { [weak self] result in
      guard let self else { return }
      if let result { self.parts[index] = result } else { self.parts.remove(at: index) }
      self.reload()
    }
    navigationController?.pushViewController(form, animated: true)
  }

  override func didTapSave() {
    guard Self.remainder(of: income, parts: parts) >= 0 else { return }
    onDone(parts)
    dismiss(animated: true)
  }
}

/// One part: destination wallet, amount in the income's currency, the rate (prefilled, editable) and
/// what arrives (read-only), with an optional fee. `onDone(nil)` removes the part.
final class SplitPartViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let income: SplitIncome
  private var part: IncomeSplitPart
  private let isNew: Bool
  private let available: Int
  private let onDone: (IncomeSplitPart?) -> Void

  private let walletButton = WalletCostsEditor.menuButton()
  private let amountInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let rateInput = Input(type: .normal, placeholder: .zeroAmountPlaceholder())
  private let feeInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let arrivesLabel = WalletViews.label(nil, Fonts.textSM, Colors.gray500, lines: 0)
  private let rateLabel = WalletViews.label(nil, Fonts.textSMBold, Colors.gray600)
  private var rateField: UIView!
  private var feeField: UIView!
  private var feeToggle: UIButton!

  init(income: SplitIncome, part: IncomeSplitPart?, available: Int, onDone: @escaping (IncomeSplitPart?) -> Void) {
    self.income = income
    self.isNew = part == nil
    let first = WalletService.shared.wallets().first?.uuid ?? ""
    self.part = part ?? IncomeSplitPart(walletUuid: first, sourceMinor: 0)
    self.available = available
    self.onDone = onDone
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = (isNew ? "wallet.split.newPart" : "wallet.split.editPart").localized
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.split.savePart".localized, for: .normal)

    walletButton.heightAnchor.constraint(equalToConstant: Metrics.inputHeight).isActive = true
    walletButton.showsMenuAsPrimaryAction = true
    amountInput.setCurrency(income.currency)
    if part.sourceMinor > 0 { amountInput.setCentsValue(part.sourceMinor) }
    amountInput.textField.addTarget(self, action: #selector(changed), for: .editingChanged)
    rateInput.textField.keyboardType = .decimalPad
    rateInput.textField.addTarget(self, action: #selector(changed), for: .editingChanged)
    feeInput.textField.addTarget(self, action: #selector(changed), for: .editingChanged)

    rateField = UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [rateLabel, rateInput])
    feeField = field("wallet.split.fee".localized, feeInput)
    feeToggle = UIButton(type: .system)
    feeToggle.setTitle("wallet.split.addFee".localized, for: .normal)
    feeToggle.titleLabel?.font = Fonts.textSMBold.font
    feeToggle.setTitleColor(Colors.mainMagenta, for: .normal)
    feeToggle.contentHorizontalAlignment = .leading
    feeToggle.addTarget(self, action: #selector(showFee), for: .touchUpInside)
    feeField.isHidden = part.feeMinor == 0

    stack.addArrangedSubview(field("wallet.split.destination".localized, walletButton))
    stack.addArrangedSubview(field("wallet.split.amount".localized(ForeignCurrencyService.symbol(for: income.currency)), amountInput))
    stack.addArrangedSubview(rateField)
    stack.addArrangedSubview(arrivesLabel)
    stack.addArrangedSubview(feeToggle)
    stack.addArrangedSubview(feeField)
    if !isNew {
      let remove = Button(variant: .outlined, label: "wallet.split.removePart".localized)
      remove.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight).isActive = true
      remove.addTarget(self, action: #selector(removePart), for: .touchUpInside)
      stack.addArrangedSubview(remove)
    }
    walletChanged(prefillRate: part.rateMicros == nil)
  }

  private var wallet: Wallet? { service.wallet(uuid: part.walletUuid) }
  private var converts: Bool { wallet.map { $0.currency != income.currency } ?? false }

  private func walletChanged(prefillRate: Bool) {
    let wallets = service.wallets()
    walletButton.setTitle("  " + (wallet.map { "\($0.name) · \(ForeignCurrencyService.symbol(for: $0.currency))" } ?? ""), for: .normal)
    walletButton.menu = UIMenu(children: wallets.map { w in
      UIAction(title: w.name, subtitle: w.currency, image: AccountSwitcher.glyph(w.currency),
               state: w.uuid == part.walletUuid ? .on : .off) { [weak self] _ in
        self?.part.walletUuid = w.uuid
        self?.part.rateMicros = nil
        self?.walletChanged(prefillRate: true)
      }
    })
    if let wallet {
      rateLabel.text = "wallet.split.rate".localized(ForeignCurrencyService.symbol(for: service.mainCurrency), ForeignCurrencyService.symbol(for: wallet.currency))
      feeInput.setCurrency(wallet.currency)
      if part.feeMinor > 0 { feeInput.setCentsValue(part.feeMinor) }
    }
    // Prefilled with the rate of the income's day when cached, else the latest; always editable.
    if prefillRate, converts, let wallet,
       let rate = income.date.flatMap({ service.dayRate(wallet.currency, on: Date(timeIntervalSince1970: TimeInterval($0))) })
         ?? ForeignCurrencyService.shared.cachedLatest(for: wallet.currency)?.rateMicros {
      part.rateMicros = rate
    }
    rateInput.textField.text = part.rateMicros.map { WalletText.rate($0) }
    rateField.isHidden = !converts
    feeToggle.isHidden = !converts || !feeField.isHidden
    if !converts { feeField.isHidden = true }
    updatePreview()
  }

  @objc private func showFee() {
    feeField.isHidden = false
    feeToggle.isHidden = true
  }

  @objc private func changed() {
    part.sourceMinor = amountInput.centsValue
    if converts { part.rateMicros = Self.micros(from: rateInput.textField.text) }
    part.feeMinor = feeField.isHidden ? 0 : feeInput.centsValue
    updatePreview()
  }

  private func updatePreview() {
    guard let wallet else { return }
    let over = part.sourceMinor > available
    if over {
      arrivesLabel.textColor = Colors.mainRed
      arrivesLabel.text = "wallet.split.overTotal".localized
    } else if let q = service.quote(part, income: income) {
      arrivesLabel.textColor = Colors.gray500
      arrivesLabel.text = "≈ " + WalletText.money(q.receivedMinor, wallet.currency)
    } else {
      arrivesLabel.textColor = Colors.gray500
      arrivesLabel.text = converts && part.rateMicros == nil ? "wallet.split.needRate".localized : nil
    }
    let valid = !over && part.sourceMinor > 0 && service.quote(part, income: income) != nil
    saveButton.isEnabled = valid
    saveButton.alpha = valid ? 1 : 0.5
  }

  /// "5,7651" in the phone's format → 5_765_100.
  static func micros(from text: String?) -> Int? {
    guard let text, !text.isEmpty else { return nil }
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.locale = .autoupdatingCurrent
    guard let n = f.number(from: text) else { return nil }
    let value = (n.decimalValue * Decimal(FxMath.microsPerUnit) as NSDecimalNumber).rounding(accordingToBehavior: nil)
    return value.intValue > 0 ? value.intValue : nil
  }

  @objc private func removePart() {
    onDone(nil)
    navigationController?.popViewController(animated: true)
  }

  override func didTapSave() {
    changed()
    guard saveButton.isEnabled else { return }
    onDone(part)
    navigationController?.popViewController(animated: true)
  }

  override func didTapClose() { navigationController?.popViewController(animated: true) }
}

/// Deleting an income that was split never happens silently: the user picks whether its parts go
/// too or stay as plain transfers.
enum SplitDeleteAlert {
  /// Returns false when the income has no parts (the caller deletes as usual). Otherwise asks, then
  /// calls `proceed` (the caller deletes the income) or `cancel`.
  static func askIfSplit(
    incomeId: Int?, from vc: UIViewController, proceed: @escaping () -> Void, cancel: @escaping () -> Void = {}
  ) -> Bool {
    guard let incomeId, !WalletService.shared.splitEntries(incomeId: incomeId).isEmpty else { return false }
    let alert = UIAlertController(
      title: "wallet.split.deleteTitle".localized, message: "wallet.split.deleteMessage".localized,
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "wallet.split.deleteAll".localized, style: .destructive) { _ in
      try? WalletService.shared.releaseSplit(incomeId: incomeId, deleteParts: true)
      proceed()
    })
    alert.addAction(UIAlertAction(title: "wallet.split.deleteIncomeOnly".localized, style: .default) { _ in
      try? WalletService.shared.releaseSplit(incomeId: incomeId, deleteParts: false)
      proceed()
    })
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel) { _ in cancel() })
    vc.present(alert, animated: true)
    return true
  }
}
