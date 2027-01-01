//
//  WalletForms.swift
//  Finova
//
//  Bottom-sheet forms: create/edit a wallet, a transfer (mockup d), and an income or expense made
//  directly in a wallet. Inputs are the app's `Input`; amounts follow the phone's locale.
//

import UIKit

/// A sheet with the app's form header ("NOVA TRANSFERÊNCIA" + ✕), a column of fields and one
/// magenta button at the bottom.
class WalletFormViewController: UIViewController {
  let titleLabel = UILabel()
  let stack = UIStackView()
  let saveButton = Button(variant: .base, label: "")
  private let scroll = UIScrollView()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Colors.sheetSurface

    titleLabel.fontStyle = Fonts.titleXS
    titleLabel.textColor = Colors.gray700
    let close = UIButton(type: .system)
    close.setImage(UIImage(named: "x"), for: .normal)
    close.tintColor = Colors.gray500
    close.accessibilityLabel = "wallet.close".localized
    close.addTarget(self, action: #selector(didTapClose), for: .touchUpInside)
    let header = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [titleLabel, close])
    header.alignment = .center
    header.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)

    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.keyboardDismissMode = .interactive
    view.addSubview(scroll)
    stack.axis = .vertical
    stack.spacing = Metrics.spacing4
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)

    saveButton.translatesAutoresizingMaskIntoConstraints = false
    saveButton.addTarget(self, action: #selector(didTapSave), for: .touchUpInside)
    view.addSubview(saveButton)

    // Sides on the safe area, not the edges: on the closed iPhone Duo a sheet runs under the status
    // column on the right, which covered the close button and the end of each field. Every other
    // phone and the iPad have no side inset here, so nothing moves there.
    let sides = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.spacing7),
      header.leadingAnchor.constraint(equalTo: sides.leadingAnchor, constant: Metrics.spacing6),
      header.trailingAnchor.constraint(equalTo: sides.trailingAnchor, constant: -Metrics.spacing6),
      close.widthAnchor.constraint(equalToConstant: Metrics.spacing5), close.heightAnchor.constraint(equalToConstant: Metrics.spacing5),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Metrics.spacing5),
      scroll.leadingAnchor.constraint(equalTo: sides.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: sides.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -Metrics.spacing4),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing6),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing6),
      saveButton.leadingAnchor.constraint(equalTo: sides.leadingAnchor, constant: Metrics.spacing6),
      saveButton.trailingAnchor.constraint(equalTo: sides.trailingAnchor, constant: -Metrics.spacing6),
      saveButton.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
      saveButton.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -Metrics.spacing4),
    ])
    // The fields shrink to the space above the keyboard: keep the one being typed in visible.
    NotificationCenter.default.addObserver(
      self, selector: #selector(keyboardDidShow), name: UIResponder.keyboardDidShowNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(keyboardDidShow), name: UITextField.textDidBeginEditingNotification, object: nil)
  }

  @objc private func keyboardDidShow() {
    // After the keyboard and the sheet have settled, or the frames are still the old ones.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.revealFirstResponder() }
  }

  private func revealFirstResponder() {
    guard let field = Self.firstResponder(in: stack) else { return }
    view.layoutIfNeeded()
    // Content coordinates of the field; scroll just enough that its bottom clears the Save button.
    let rect = field.convert(field.bounds, to: stack)
    let visible = scroll.bounds.height
    let maxOffset = max(0, scroll.contentSize.height - visible)
    let target = min(maxOffset, max(0, rect.maxY + Metrics.spacing4 - visible))
    if target > scroll.contentOffset.y || rect.minY < scroll.contentOffset.y {
      scroll.setContentOffset(CGPoint(x: 0, y: rect.minY < scroll.contentOffset.y ? rect.minY : target), animated: true)
    }
  }

  private static func firstResponder(in view: UIView) -> UIView? {
    if view.isFirstResponder { return view }
    for sub in view.subviews { if let found = firstResponder(in: sub) { return found } }
    return nil
  }

  func field(_ label: String, _ view: UIView) -> UIView {
    let l = WalletViews.label(label, Fonts.textSMBold, Colors.gray600)
    return UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [l, view])
  }

  func dateInput() -> Input {
    let input = Input(type: .date(style: .fullDate), placeholder: "00/00/0000", icon: UIImage(named: "calendar"))
    input.textField.text = WalletText.fullDate(Date())
    return input
  }

  func date(from input: Input) -> Date {
    input.textField.text.flatMap { DateFormatter.fullDateFormatter.date(from: $0) } ?? Date()
  }

  /// Noon of the picked day, so a time zone change never moves the entry to another day.
  func noon(_ date: Date) -> Date {
    Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
  }

  /// A refused write in a group says who did not give access; anything else is the plain error.
  func showFailure(_ error: Error) {
    if let denied = error as? GroupWriteDenied { return GroupLockedAction.showDenied(denied, from: self) }
    showError("wallet.form.failed".localized)
  }

  func showError(_ message: String) {
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default))
    present(alert, animated: true)
  }

  @objc func didTapSave() {}
  @objc func didTapClose() { dismiss(animated: true) }
}

// MARK: - Costs of one account (spread, fee, IOF, fixed fee)

/// The "Custos desta conta" block, used by the wallet form (the account's defaults) and the transfer
/// form (this one transfer only). Same inputs and units as the 1.7.0 FX fields.
final class WalletCostsEditor: UIStackView {
  private let mainCurrency: String
  private let walletCurrency: String
  private let spreadInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let feeInput = WalletCostsEditor.percentInput()
  private let iofInput = WalletCostsEditor.percentInput()
  private let fixedInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let fixedCurrencyButton = WalletCostsEditor.menuButton()
  private var fixedCurrency: String
  var onChange: (() -> Void)?

  init(walletCurrency: String, mainCurrency: String, costs: WalletCosts) {
    self.walletCurrency = walletCurrency
    self.mainCurrency = mainCurrency
    self.fixedCurrency = costs.fixedFeeCurrency ?? walletCurrency
    super.init(frame: .zero)
    axis = .vertical
    spacing = Metrics.spacing3

    spreadInput.setCurrency(mainCurrency)
    fixedInput.setCurrency(fixedCurrency)
    for input in [spreadInput, feeInput, iofInput, fixedInput] {
      input.addDoneButtonToolbar()
      input.textField.addTarget(self, action: #selector(changed), for: .editingChanged)
    }
    set(costs)

    // A wallet in the main currency converts nothing: only the fixed fee (a TED fee, say) shows.
    let converts = walletCurrency.uppercased() != mainCurrency.uppercased()
    if converts {
      addArrangedSubview(Self.fieldRow(
        "wallet.costs.spread".localized,
        "wallet.costs.spreadHint".localized(ForeignCurrencyService.symbol(for: walletCurrency)), spreadInput))
      addArrangedSubview(Self.fieldRow("wallet.costs.fee".localized, nil, feeInput))
      addArrangedSubview(Self.fieldRow("wallet.costs.iof".localized, "wallet.costs.iofHint".localized, iofInput))
    }
    fixedCurrencyButton.isHidden = !converts
    let fixedRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [fixedCurrencyButton, fixedInput])
    fixedRow.distribution = .fillEqually
    addArrangedSubview(UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [
      WalletViews.label("wallet.costs.fixed".localized, Fonts.textSM), fixedRow,
    ]))
    updateFixedCurrencyMenu()
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Nil while a percent field holds text that is not a percent from 0 to 99,99.
  var costs: WalletCosts? {
    guard let fee = FxMath.feeBps(fromText: feeInput.textField.text ?? ""),
          let iof = FxMath.feeBps(fromText: iofInput.textField.text ?? "") else { return nil }
    let iofEmpty = (iofInput.textField.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    return WalletCosts(
      spreadMicros: spreadInput.centsValue * microsPerMinor, feeBps: fee, iofBps: iofEmpty ? nil : iof,
      fixedFeeMinor: fixedInput.centsValue, fixedFeeCurrency: fixedCurrency)
  }

  func set(_ costs: WalletCosts) {
    spreadInput.setCentsValue(costs.spreadMicros / microsPerMinor)
    if costs.spreadMicros == 0 { spreadInput.textField.text = nil }
    feeInput.textField.text = costs.feeBps > 0 ? AddTransactionModalView.feeDisplay(costs.feeBps) : nil
    iofInput.textField.text = costs.iofBps.map { AddTransactionModalView.feeDisplay($0) }
    fixedCurrency = costs.fixedFeeCurrency ?? walletCurrency
    fixedInput.setCurrency(fixedCurrency)
    fixedInput.setCentsValue(costs.fixedFeeMinor)
    if costs.fixedFeeMinor == 0 { fixedInput.textField.text = nil }
    updateFixedCurrencyMenu()
  }

  /// Marks a percent field red while its text is not a percent.
  func showErrors() {
    feeInput.setError(FxMath.feeBps(fromText: feeInput.textField.text ?? "") == nil)
    iofInput.setError(FxMath.feeBps(fromText: iofInput.textField.text ?? "") == nil)
  }

  private var microsPerMinor: Int {
    let digits = CurrencyUtils.fractionDigits(for: mainCurrency)
    return Int(truncating: NSDecimalNumber(decimal: pow(10, max(0, 6 - digits))))
  }

  private func updateFixedCurrencyMenu() {
    fixedCurrencyButton.setTitle("\(fixedCurrency) · \(ForeignCurrencyService.symbol(for: fixedCurrency))  ▾", for: .normal)
    fixedCurrencyButton.menu = UIMenu(children: [walletCurrency, mainCurrency].map { code in
      UIAction(title: "\(code) · \(ForeignCurrencyService.symbol(for: code))", state: code == fixedCurrency ? .on : .off) { [weak self] _ in
        guard let self else { return }
        self.fixedCurrency = code
        self.fixedInput.setCurrency(code)
        self.updateFixedCurrencyMenu()
        self.changed()
      }
    })
  }

  @objc private func changed() {
    showErrors()
    onChange?()
  }

  static func percentInput() -> Input {
    let input = Input(type: .normal, placeholder: .zeroAmountPlaceholder())
    input.textField.keyboardType = .decimalPad
    let suffix = UILabel()
    suffix.text = "%"
    suffix.font = Fonts.input.font
    suffix.textColor = Colors.gray500
    suffix.sizeToFit()
    input.textField.rightView = suffix
    input.textField.rightViewMode = .always
    return input
  }

  /// The app's input look (gray box, border, input font) on a button that opens a menu.
  static func menuButton() -> UIButton {
    let b = UIButton(type: .system)
    b.contentHorizontalAlignment = .leading
    b.titleLabel?.font = Fonts.input.font
    b.setTitleColor(Colors.gray700, for: .normal)
    b.backgroundColor = Colors.gray200
    b.layer.cornerRadius = CornerRadius.large
    b.layer.borderWidth = 1
    b.dynamicBorderColor = Colors.gray300
    b.contentEdgeInsets = UIEdgeInsets(top: 0, left: Metrics.spacing4, bottom: 0, right: Metrics.spacing4)
    b.heightAnchor.constraint(equalToConstant: Metrics.inputHeight).isActive = true
    b.showsMenuAsPrimaryAction = true
    return b
  }

  /// Label + hint on the left, the input on the right (the 1.7.0 FX rows).
  static func fieldRow(_ title: String, _ hint: String?, _ input: Input) -> UIView {
    var texts: [UIView] = [WalletViews.label(title, Fonts.textSM)]
    if let hint { texts.append(WalletViews.label(hint, Fonts.textXS, Colors.gray500, lines: 0)) }
    let left = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: texts)
    input.widthAnchor.constraint(equalToConstant: 128).isActive = true
    let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [left, input])
    row.alignment = .center
    return row
  }
}

// MARK: - Create / edit a wallet

final class WalletEditFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let wallet: Wallet?
  private let nameInput = Input(placeholder: "wallet.form.namePlaceholder".localized)
  private let openingInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let currencyButton = WalletCostsEditor.menuButton()
  private lazy var dateField = dateInput()
  private var currency = WalletService.shared.mainCurrency
  private var costsEditor: WalletCostsEditor!
  private let costsHolder = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [])

  init(wallet: Wallet?) {
    self.wallet = wallet
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = (wallet == nil ? "wallet.form.newTitle" : "wallet.form.editTitle").localized
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.save".localized, for: .normal)

    if let wallet {
      currency = wallet.currency
      nameInput.textField.text = wallet.name
      dateField.textField.text = WalletText.fullDate(Date(timeIntervalSince1970: TimeInterval(wallet.openingDate)))
    }
    openingInput.setCurrency(currency)
    openingInput.addDoneButtonToolbar()
    if let wallet { openingInput.setCentsValue(wallet.openingBalanceMinor) }
    currencyButton.isEnabled = wallet == nil
    updateCurrencyButton()

    stack.addArrangedSubview(field("wallet.form.name".localized, nameInput))
    stack.addArrangedSubview(field("wallet.form.currency".localized, currencyButton))
    let openingRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [
      field("wallet.form.opening".localized, openingInput), field("wallet.form.openingDate".localized, dateField),
    ])
    openingRow.distribution = .fillEqually
    stack.addArrangedSubview(openingRow)
    stack.addArrangedSubview(WalletViews.label("wallet.form.openingHint".localized, Fonts.textXS, Colors.gray500, lines: 0))

    stack.addArrangedSubview(WalletViews.caption("wallet.costs.title".localized))
    stack.addArrangedSubview(WalletViews.label("wallet.costs.body".localized, Fonts.textXS, Colors.gray500, lines: 0))
    stack.addArrangedSubview(costsHolder)
    rebuildCosts(wallet?.costs ?? .defaults(for: currency))

    if let wallet {
      stack.addArrangedSubview(WalletViews.divider())
      let archive = textButton(
        (wallet.isArchived ? "wallet.form.unarchive" : "wallet.form.archive").localized, color: Colors.gray700)
      archive.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        try? self.service.setArchived(uuid: wallet.uuid, !wallet.isArchived)
        self.dismiss(animated: true)
      }, for: .touchUpInside)
      stack.addArrangedSubview(archive)
      stack.addArrangedSubview(WalletViews.label(
        "wallet.form.archiveHint".localized
          + (wallet.isArchived || service.cards(ofWallet: wallet.uuid).isEmpty
            ? "" : " " + "wallet.form.archiveCards".localized(service.mainAccountName)), Fonts.textXS, Colors.gray500, lines: 0))
      let delete = textButton("wallet.form.delete".localized, color: Colors.mainRed)
      delete.addTarget(self, action: #selector(didTapDelete), for: .touchUpInside)
      stack.addArrangedSubview(delete)
    }
  }

  private func textButton(_ title: String, color: UIColor) -> UIButton {
    let b = UIButton(type: .system)
    b.setTitle(title, for: .normal)
    b.setTitleColor(color, for: .normal)
    b.titleLabel?.font = Fonts.textSMBold.font
    b.contentHorizontalAlignment = .leading
    return b
  }

  private func rebuildCosts(_ costs: WalletCosts) {
    costsHolder.arrangedSubviews.forEach { $0.removeFromSuperview() }
    costsEditor = WalletCostsEditor(walletCurrency: currency, mainCurrency: service.mainCurrency, costs: costs)
    costsHolder.addArrangedSubview(costsEditor)
  }

  private func updateCurrencyButton() {
    currencyButton.setTitle("\(currency) · \(ForeignCurrencyService.symbol(for: currency))  ▾", for: .normal)
    let main = service.mainCurrency
    func action(_ code: String) -> UIAction {
      UIAction(title: "\(code) · \(ForeignCurrencyService.symbol(for: code))", state: code == currency ? .on : .off) { [weak self] _ in
        guard let self else { return }
        self.currency = code
        self.openingInput.setCurrency(code)
        self.updateCurrencyButton()
        // The defaults follow the currency (1.7.0 saves them per currency).
        self.rebuildCosts(.defaults(for: code, mainCurrency: main))
      }
    }
    // The main currency first (a wallet per bank), then USD, then the other common ones.
    var common = ForeignCurrencyService.commonCurrencies.filter { $0 != main }
    if let usd = common.firstIndex(of: "USD") { common.insert(common.remove(at: usd), at: 0) }
    common.insert(main, at: 0)
    let rest = ForeignCurrencyService.allCurrencies
      .filter { !common.contains($0) }.map(action)
    currencyButton.menu = UIMenu(children: [
      UIMenu(options: .displayInline, children: common.map(action)),
      UIMenu(title: "fx.picker.more".localized, children: rest),
    ])
  }

  @objc private func didTapDelete() {
    guard let wallet else { return }
    let impact = service.deleteImpact(walletUuid: wallet.uuid)
    let alert = UIAlertController(
      title: "wallet.form.deleteTitle".localized(wallet.name),
      message: "wallet.form.deleteBody".localized(impact.entries, impact.transfers)
        + (service.cards(ofWallet: wallet.uuid).isEmpty
          ? "" : "\n\n" + "wallet.form.deleteCards".localized(service.mainAccountName)),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    alert.addAction(UIAlertAction(title: "wallet.delete".localized, style: .destructive) { [weak self] _ in
      guard let self else { return }
      do {
        try self.service.deleteWallet(uuid: wallet.uuid)
        self.dismiss(animated: true)
      } catch {
        self.showFailure(error)
      }
    })
    present(alert, animated: true)
  }

  override func didTapSave() {
    view.endEditing(true)
    let name = nameInput.textField.text?.trimmingCharacters(in: .whitespaces) ?? ""
    guard !name.isEmpty else { return showError("wallet.form.nameMissing".localized) }
    guard let costs = costsEditor.costs else {
      costsEditor.showErrors()
      return showError("wallet.costs.invalid".localized)
    }
    let opening = noon(date(from: dateField))
    do {
      if let wallet {
        try service.updateWallet(
          uuid: wallet.uuid, name: name, openingBalanceMinor: openingInput.centsValue, openingDate: opening,
          costs: costs)
      } else {
        try service.createWallet(
          name: name, currency: currency, openingBalanceMinor: openingInput.centsValue, date: opening, costs: costs)
      }
      dismiss(animated: true)
    } catch WalletError.sameCurrencyAsMain {
      showError("wallet.form.sameCurrency".localized)
    } catch {
      showFailure(error)
    }
  }
}

// MARK: - Transfer (mockup d), both directions, with this transfer's costs

final class TransferFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private var from: WalletTransferSide
  private var to: WalletTransferSide
  private let fromBox = UIButton(type: .system)
  private let toBox = UIButton(type: .system)
  private let sentInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let receivedInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let breakdown = UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [])
  private let costsHolder = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [])
  private var costsEditor: WalletCostsEditor?
  private let costsToggle = UIButton(type: .system)
  private lazy var dateField = dateInput()
  /// Once the user types the received amount, the suggestion leaves it, until they type the sent amount.
  private var receivedEdited = false
  private var prefillSent: Int?
  /// Editing an existing transfer: both legs are replaced on save.
  private let editingEntry: WalletEntry?

  init(from: WalletTransferSide, to: WalletTransferSide, sentMinor: Int? = nil) {
    self.from = from
    self.to = to
    self.prefillSent = sentMinor
    self.editingEntry = nil
    super.init(nibName: nil, bundle: nil)
  }

  /// Edit a transfer from its wallet leg.
  init(editing entry: WalletEntry) {
    let other = WalletService.shared.otherSide(of: entry)
    let incoming = entry.kind == .transferIn
    self.from = incoming ? other : .wallet(entry.walletUuid)
    self.to = incoming ? .wallet(entry.walletUuid) : other
    self.prefillSent = nil
    self.editingEntry = entry
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = (editingEntry == nil ? "wallet.transfer.title" : "wallet.transfer.editTitle").localized
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.transfer.save".localized, for: .normal)

    for box in [fromBox, toBox] { WalletViews.styleSide(box) }
    let swap = WalletViews.swapButton(target: self, action: #selector(didTapSwap))
    swap.isHidden = editingEntry != nil
    let sides = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [fromBox, swap, toBox])
    sides.alignment = .center
    fromBox.widthAnchor.constraint(equalTo: toBox.widthAnchor).isActive = true
    stack.addArrangedSubview(sides)

    sentInput.textField.addTarget(self, action: #selector(sentTyped), for: .editingChanged)
    receivedInput.textField.addTarget(self, action: #selector(receivedChanged), for: .editingChanged)
    sentInput.addDoneButtonToolbar()
    receivedInput.addDoneButtonToolbar()
    stack.addArrangedSubview(field("wallet.transfer.youSend".localized, sentInput))
    stack.addArrangedSubview(field("wallet.transfer.youGet".localized, receivedInput))
    stack.addArrangedSubview(WalletViews.card([breakdown], spacing: Metrics.spacing2))

    costsToggle.setTitleColor(Colors.accentText, for: .normal)
    costsToggle.titleLabel?.font = Fonts.textSMBold.font
    costsToggle.contentHorizontalAlignment = .leading
    costsToggle.addTarget(self, action: #selector(didTapCosts), for: .touchUpInside)
    stack.addArrangedSubview(costsToggle)
    stack.addArrangedSubview(costsHolder)
    costsHolder.isHidden = true
    stack.addArrangedSubview(field("wallet.transfer.date".localized, dateField))

    configureSides()
    if let editingEntry {
      let sent = editingEntry.kind == .transferIn ? (editingEntry.counterAmountMinor ?? 0) : editingEntry.amountMinor
      let received = editingEntry.kind == .transferIn ? editingEntry.amountMinor : (editingEntry.counterAmountMinor ?? 0)
      sentInput.setCentsValue(sent)
      receivedInput.setCentsValue(received)
      receivedEdited = true
      dateField.textField.text = WalletText.fullDate(Date(timeIntervalSince1970: TimeInterval(editingEntry.date)))
      if let costs = editingEntry.costs { costsEditor?.set(costs) }
      updateBreakdown()
    } else if let prefillSent {
      sentInput.setCentsValue(prefillSent)
      sentChanged()
    }
    fetchRates()
  }

  private func fetchRates() {
    let currencies = Set([currency(of: from), currency(of: to)])
    guard currencies.count > 1 else { return }
    Task { [weak self, main = service.mainCurrency] in
      for code in currencies where code != main { _ = await ForeignCurrencyService.shared.latest(for: code) }
      await MainActor.run { self?.sentChanged() }
    }
  }

  /// Straight from one wallet to another: no costs of its own, only what was sent and what arrived.
  private var isBetweenWallets: Bool { from != .main && to != .main }

  private var walletUuid: String? {
    if case .wallet(let w) = from { return w }
    if case .wallet(let w) = to { return w }
    return nil
  }

  private var wallet: Wallet? { walletUuid.flatMap { service.wallet(uuid: $0) } }
  private var walletCurrency: String? { wallet?.currency }

  private func currency(of side: WalletTransferSide) -> String {
    switch side {
    case .main: return service.mainCurrency
    case .wallet(let w): return service.wallet(uuid: w)?.currency ?? service.mainCurrency
    }
  }

  private func name(of side: WalletTransferSide) -> String { service.name(of: side) }

  private func configureSides() {
    for (box, side, caption) in [(fromBox, from, "wallet.transfer.from"), (toBox, to, "wallet.transfer.to")] {
      WalletViews.setSide(
        box, caption: caption.localized,
        name: "\(name(of: side)) · \(ForeignCurrencyService.symbol(for: currency(of: side)))")
    }
    // Either side can be the main account or any wallet. Not while editing.
    fromBox.menu = sideMenu(picked: from) { [weak self] side in
      guard let self else { return }
      if side == self.to { self.to = self.from }
      self.from = side
    }
    toBox.menu = sideMenu(picked: to) { [weak self] side in
      guard let self else { return }
      if side == self.from { self.from = self.to }
      self.to = side
    }
    sentInput.setCurrency(currency(of: from))
    receivedInput.setCurrency(currency(of: to))
    costsHolder.arrangedSubviews.forEach { $0.removeFromSuperview() }
    costsEditor = nil
    costsToggle.isHidden = isBetweenWallets
    if isBetweenWallets { costsHolder.isHidden = true }
    // This transfer's costs start from the wallet's own costs.
    if let wallet, !isBetweenWallets {
      let editor = WalletCostsEditor(walletCurrency: wallet.currency, mainCurrency: service.mainCurrency, costs: wallet.costs)
      editor.onChange = { [weak self] in self?.sentChanged() }
      costsEditor = editor
      costsHolder.addArrangedSubview(editor)
    }
    updateCostsToggle()
    updateBreakdown()
  }

  private func sideMenu(picked: WalletTransferSide, pick: @escaping (WalletTransferSide) -> Void) -> UIMenu? {
    let wallets = service.wallets()
    let hasFamily = FamilyMoneyService.current?.groups.isEmpty == false
    guard editingEntry == nil, wallets.count > 1 || hasFamily else { return nil }
    let asOf = BalancesViewController.readDate(projectionMonths: nil)
    func action(_ side: WalletTransferSide, _ balance: Int) -> UIAction {
      UIAction(
        title: name(of: side), subtitle: WalletText.shown(WalletText.money(balance, currency(of: side))),
        state: side == picked ? .on : .off
      ) { [weak self] _ in
        pick(side)
        self?.configureSides()
        self?.sentChanged()
        self?.fetchRates()
      }
    }
    var children: [UIMenuElement] = [action(.main, TransactionLedgerService().balanceAsOf(asOf))]
    children += wallets.map { action(.wallet($0.uuid), service.balance(walletUuid: $0.uuid, asOf: asOf)) }
    // Money between Personal and a family group has its own form.
    if hasFamily {
      children.append(UIMenu(options: .displayInline, children: [
        UIAction(title: "family.transfer.family".localized) { [weak self] _ in
          guard let form = FamilyTransferViewController() else { return }
          self?.navigationController?.setViewControllers([form], animated: false)
        }
      ]))
    }
    return UIMenu(title: "wallet.transfer.pickWallet".localized, children: children)
  }

  private func updateCostsToggle() {
    costsToggle.setTitle(
      (costsHolder.isHidden ? "wallet.transfer.costsShow" : "wallet.transfer.costsHide").localized, for: .normal)
  }

  @objc private func didTapCosts() {
    costsHolder.isHidden.toggle()
    updateCostsToggle()
  }

  @objc private func didTapSwap() {
    swap(&from, &to)
    let sent = sentInput.centsValue
    let received = receivedInput.centsValue
    configureSides()
    sentInput.setCentsValue(received)
    receivedInput.setCentsValue(sent)
    updateBreakdown()
  }

  /// The user typed the sent amount: the received amount follows it again, even after a manual
  /// change (Arthur, 2026-12-14). Typing the received amount after that keeps it.
  @objc private func sentTyped() {
    receivedEdited = false
    sentChanged()
  }

  @objc private func sentChanged() {
    if !receivedEdited, let received = isBetweenWallets ? crossAmount() : quote()?.netReceivedMinor {
      receivedInput.setCentsValue(received)
    }
    updateBreakdown()
  }

  @objc private func receivedChanged() {
    receivedEdited = true
    updateBreakdown()
  }

  /// What should arrive in the other wallet at today's rates. Nil with no rate yet.
  private func crossAmount() -> Int? {
    service.crossAmount(sentInput.centsValue, from: currency(of: from), to: currency(of: to))
  }

  private var isMainFrom: Bool { if case .main = from { return true } else { return false } }

  /// Today's rate + this transfer's costs applied to what is sent. Nil offline with no cached rate.
  private func quote() -> WalletCostBreakdown? {
    guard !isBetweenWallets, let currency = walletCurrency, let market = ForeignCurrencyService.shared.cachedLatest(for: currency),
          sentInput.centsValue > 0 else { return nil }
    return WalletCostMath.quote(
      sentMinor: sentInput.centsValue, mainToWallet: isMainFrom, marketRateMicros: market.rateMicros,
      costs: costsEditor?.costs ?? wallet?.costs ?? .none, walletCurrency: currency,
      mainCurrency: service.mainCurrency)
  }

  /// Market rate, provider rate, fee, IOF, fixed fee, net received, and the real rate implied by the
  /// two amounts as typed (the one that is saved).
  private func updateBreakdown() {
    breakdown.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if isBetweenWallets { return updateCrossBreakdown() }
    guard let currency = walletCurrency else { return }
    let main = service.mainCurrency
    // Same currency on both sides: no rate lines, only a fixed fee and what arrives.
    let same = currency.uppercased() == main.uppercased()
    let costs = same
      ? (costsEditor?.costs ?? wallet?.costs ?? .none).withoutConversionCosts
      : costsEditor?.costs ?? wallet?.costs ?? .none
    if let q = quote() {
      if !same {
        breakdown.addArrangedSubview(WalletViews.keyValue(
          "wallet.costs.marketRate".localized,
          ForeignCurrencyService.rateText(rateMicros: q.marketRateMicros, currency: currency, appCurrency: main), bold: false))
      }
      if costs.spreadMicros > 0 {
        breakdown.addArrangedSubview(WalletViews.keyValue(
          "wallet.costs.providerRate".localized,
          ForeignCurrencyService.rateText(rateMicros: q.providerRateMicros, currency: currency, appCurrency: main), bold: false))
      }
      if costs.feeBps > 0 {
        breakdown.addArrangedSubview(WalletViews.keyValue(
          "wallet.costs.feeLine".localized(AddTransactionModalView.feeDisplay(costs.feeBps)),
          "\u{2212}" + WalletText.main(q.feeMainMinor), bold: false))
      }
      if let iof = costs.iofBps, iof > 0 {
        breakdown.addArrangedSubview(WalletViews.keyValue(
          "wallet.costs.iofLine".localized(AddTransactionModalView.feeDisplay(iof)),
          "\u{2212}" + WalletText.main(q.iofMainMinor), bold: false))
      }
      if q.fixedFeeMinor > 0 {
        breakdown.addArrangedSubview(WalletViews.keyValue(
          "wallet.costs.fixedLine".localized,
          "\u{2212}" + WalletText.money(q.fixedFeeMinor, q.fixedFeeCurrency ?? currency), bold: false))
      }
      breakdown.addArrangedSubview(WalletViews.divider())
      breakdown.addArrangedSubview(WalletViews.keyValue(
        "wallet.costs.netEstimate".localized,
        WalletText.money(q.netReceivedMinor, self.currency(of: to))))
    } else {
      breakdown.addArrangedSubview(WalletViews.label("wallet.costs.noRate".localized, Fonts.textXS, Colors.gray500, lines: 0))
    }
    if same { return }
    let mainMinor = isMainFrom ? sentInput.centsValue : receivedInput.centsValue
    let walletMinor = isMainFrom ? receivedInput.centsValue : sentInput.centsValue
    if let rate = FxMath.impliedRateMicros(
      typedAmount: mainMinor, fxAmount: walletMinor,
      fxDigits: CurrencyUtils.fractionDigits(for: currency), baseDigits: CurrencyUtils.fractionDigits(for: main)) {
      breakdown.addArrangedSubview(WalletViews.keyValue(
        "wallet.transfer.rateUsed".localized,
        ForeignCurrencyService.rateText(rateMicros: rate, currency: currency, appCurrency: main)))
    }
    breakdown.addArrangedSubview(WalletViews.label("wallet.transfer.rateNote".localized, Fonts.textXS, Colors.gray500, lines: 0))
  }

  private func updateCrossBreakdown() {
    guard let estimate = crossAmount() else {
      breakdown.addArrangedSubview(WalletViews.label("wallet.costs.noRate".localized, Fonts.textXS, Colors.gray500, lines: 0))
      return
    }
    breakdown.addArrangedSubview(WalletViews.keyValue(
      "wallet.costs.netEstimate".localized, WalletText.money(estimate, currency(of: to))))
  }

  override func didTapSave() {
    view.endEditing(true)
    guard sentInput.centsValue > 0, receivedInput.centsValue > 0 else {
      return showError("wallet.transfer.amountsMissing".localized)
    }
    guard let costs = isBetweenWallets ? WalletCosts.none : costsEditor?.costs ?? wallet?.costs else {
      costsEditor?.showErrors()
      costsHolder.isHidden = false
      updateCostsToggle()
      return showError("wallet.costs.invalid".localized)
    }
    let q = quote()
    let when = noon(date(from: dateField))
    do {
      if let editingEntry, let transferUuid = editingEntry.transferUuid {
        try service.replaceTransfer(
          transferUuid: transferUuid, from: from, to: to, sentMinor: sentInput.centsValue,
          receivedMinor: receivedInput.centsValue, date: when,
          marketRateMicros: q?.marketRateMicros ?? editingEntry.marketRateMicros, costs: costs, breakdown: q)
      } else {
        try service.transfer(
          from: from, to: to, sentMinor: sentInput.centsValue, receivedMinor: receivedInput.centsValue, date: when,
          marketRateMicros: q?.marketRateMicros, costs: costs, breakdown: q)
      }
      dismiss(animated: true)
    } catch {
      logError("[Wallet] transfer failed: \(error)")
      showFailure(error)
    }
  }
}

// MARK: - Income or expense in a wallet

final class WalletEntryFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let walletUuid: String
  private let kind: WalletEntryKind
  private let titleInput = Input(placeholder: "addTransactionModal.input.transactionTitle".localized)
  private let categoryInput = Input(
    type: .picker(values: []),
    placeholder: "addTransactionModal.input.category".localized, icon: UIImage(named: "tag"), iconPosition: .left)
  private let amountInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private lazy var dateField = dateInput()
  private let editingEntry: WalletEntry?

  init(walletUuid: String, kind: WalletEntryKind) {
    self.walletUuid = walletUuid
    self.kind = kind
    self.editingEntry = nil
    super.init(nibName: nil, bundle: nil)
  }

  init(editing entry: WalletEntry) {
    self.walletUuid = entry.walletUuid
    self.kind = entry.kind
    self.editingEntry = entry
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    let wallet = service.wallet(uuid: walletUuid)
    titleLabel.text = editingEntry != nil
      ? (kind == .income ? "wallet.entry.editIncome" : "wallet.entry.editExpense").localized
      : (kind == .income ? "wallet.entry.newIncome" : "wallet.entry.newExpense").localized(wallet?.name ?? "")
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.save".localized, for: .normal)
    amountInput.setCurrency(wallet?.currency ?? "USD")
    amountInput.addDoneButtonToolbar()
    categoryInput.useCategorySheet { CategoryCatalog.shared.pickable() }
    let entryKind = kind
    categoryInput.categoryTransactionType = { entryKind == .income ? .income : .expense }
    stack.addArrangedSubview(titleInput)
    stack.addArrangedSubview(categoryInput)
    let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [amountInput, dateField])
    row.distribution = .fillEqually
    stack.addArrangedSubview(row)
    stack.addArrangedSubview(WalletViews.label(
      (kind == .income ? "wallet.entry.incomeNote" : "wallet.entry.expenseNote").localized(wallet?.currency ?? ""),
      Fonts.textXS, Colors.gray500, lines: 0))
    if let editingEntry {
      titleInput.textField.text = editingEntry.title
      if let category = TransactionCategory.stored(editingEntry.category) { categoryInput.selectCategory(category) }
      amountInput.setCentsValue(editingEntry.amountMinor)
      dateField.textField.text = WalletText.fullDate(Date(timeIntervalSince1970: TimeInterval(editingEntry.date)))
    }
  }

  override func didTapSave() {
    view.endEditing(true)
    guard amountInput.centsValue > 0 else { return showError("wallet.transfer.amountsMissing".localized) }
    // By key, not by the shown name: names are user text now and can repeat across languages.
    let category = categoryInput.selectedCategory?.key
    let title = titleInput.textField.text?.trimmingCharacters(in: .whitespaces)
    let when = noon(date(from: dateField))
    if let editingEntry {
      do {
        try service.updateEntry(
          uuid: editingEntry.uuid, amountMinor: amountInput.centsValue, date: when,
          title: title?.isEmpty == false ? title : nil, category: category ?? editingEntry.category)
        dismiss(animated: true)
      } catch {
        showFailure(error)
      }
      return
    }
    // An income keeps its value in reais on the day received (history and the ≈ total only).
    var rate: Int?
    var counter: Int?
    if kind == .income, let currency = service.wallet(uuid: walletUuid)?.currency,
       let quote = ForeignCurrencyService.shared.cachedLatest(for: currency) {
      rate = quote.rateMicros
      counter = FxConversion.convert(
        fxAmount: amountInput.centsValue, currency: currency, rateMicros: quote.rateMicros, appCurrency: service.mainCurrency)
    }
    do {
      try service.addEntry(
        walletUuid: walletUuid, kind: kind, amountMinor: amountInput.centsValue, date: when,
        title: title?.isEmpty == false ? title : nil,
        category: category ?? (kind == .income ? TransactionCategory.salary.key : TransactionCategory.miscellaneous.key),
        rateMicros: rate, counterAmountMinor: counter)
      dismiss(animated: true)
    } catch {
      showFailure(error)
    }
  }
}
