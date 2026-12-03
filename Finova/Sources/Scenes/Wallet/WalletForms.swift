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
  let saveButton = UIButton(type: .system)
  private let scroll = UIScrollView()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Colors.gray100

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

    saveButton.titleLabel?.font = Fonts.buttonMD.font
    saveButton.setTitleColor(.white, for: .normal)
    saveButton.backgroundColor = Colors.mainMagenta
    saveButton.layer.cornerRadius = CornerRadius.large
    saveButton.translatesAutoresizingMaskIntoConstraints = false
    saveButton.addTarget(self, action: #selector(didTapSave), for: .touchUpInside)
    view.addSubview(saveButton)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.spacing7),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing6),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing6),
      close.widthAnchor.constraint(equalToConstant: 20), close.heightAnchor.constraint(equalToConstant: 20),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Metrics.spacing5),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -Metrics.spacing4),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing6),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing6),
      saveButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing6),
      saveButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing6),
      saveButton.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
      saveButton.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -Metrics.spacing4),
    ])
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

  func showError(_ message: String) {
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default))
    present(alert, animated: true)
  }

  @objc func didTapSave() {}
  @objc func didTapClose() { dismiss(animated: true) }
}

// MARK: - Create / edit a wallet

final class WalletEditFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let wallet: Wallet?
  private let nameInput = Input(placeholder: "wallet.form.namePlaceholder".localized)
  private let openingInput = Input(type: .currency, placeholder: "0,00")
  private let currencyButton = UIButton(type: .system)
  private var currency = "USD"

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
    } else if currency == service.mainCurrency {
      currency = "EUR"
    }
    openingInput.setCurrency(currency)
    if let wallet { openingInput.setCentsValue(wallet.openingBalanceMinor) }

    currencyButton.contentHorizontalAlignment = .leading
    currencyButton.titleLabel?.font = Fonts.input.font
    currencyButton.setTitleColor(Colors.gray700, for: .normal)
    currencyButton.backgroundColor = Colors.gray200
    currencyButton.layer.cornerRadius = CornerRadius.large
    currencyButton.layer.borderWidth = 1
    currencyButton.layer.borderColor = Colors.gray300.cgColor
    currencyButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: Metrics.spacing4, bottom: 0, right: Metrics.spacing4)
    currencyButton.heightAnchor.constraint(equalToConstant: Metrics.inputHeight).isActive = true
    currencyButton.isEnabled = wallet == nil
    currencyButton.showsMenuAsPrimaryAction = true
    updateCurrencyButton()

    stack.addArrangedSubview(field("wallet.form.name".localized, nameInput))
    stack.addArrangedSubview(field("wallet.form.currency".localized, currencyButton))
    stack.addArrangedSubview(field("wallet.form.opening".localized, openingInput))
    stack.addArrangedSubview(WalletViews.label("wallet.form.openingHint".localized, Fonts.textXS, Colors.gray500, lines: 0))

    if let wallet {
      let archive = UIButton(type: .system)
      archive.setTitle("wallet.form.archive".localized, for: .normal)
      archive.setTitleColor(Colors.mainRed, for: .normal)
      archive.titleLabel?.font = Fonts.textSMBold.font
      archive.contentHorizontalAlignment = .leading
      archive.addAction(UIAction { [weak self] _ in
        try? self?.service.setArchived(uuid: wallet.uuid, true)
        self?.dismiss(animated: true)
      }, for: .touchUpInside)
      stack.addArrangedSubview(archive)
    }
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
      }
    }
    let common = ForeignCurrencyService.commonCurrencies.filter { $0 != main }.map(action)
    let rest = ForeignCurrencyService.allCurrencies
      .filter { $0 != main && !ForeignCurrencyService.commonCurrencies.contains($0) }.map(action)
    currencyButton.menu = UIMenu(children: [
      UIMenu(options: .displayInline, children: common),
      UIMenu(title: "fx.picker.more".localized, children: rest),
    ])
  }

  override func didTapSave() {
    let name = nameInput.textField.text?.trimmingCharacters(in: .whitespaces) ?? ""
    guard !name.isEmpty else { return showError("wallet.form.nameMissing".localized) }
    do {
      if let wallet {
        try service.updateWallet(uuid: wallet.uuid, name: name, openingBalanceMinor: openingInput.centsValue)
      } else {
        try service.createWallet(name: name, currency: currency, openingBalanceMinor: openingInput.centsValue)
      }
      dismiss(animated: true)
    } catch WalletError.sameCurrencyAsMain {
      showError("wallet.form.sameCurrency".localized)
    } catch {
      showError("wallet.form.failed".localized)
    }
  }
}

// MARK: - Transfer (mockup d)

final class TransferFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private var from: WalletTransferSide
  private var to: WalletTransferSide
  private let fromBox = UIButton(type: .system)
  private let toBox = UIButton(type: .system)
  private let sentInput = Input(type: .currency, placeholder: "0,00")
  private let receivedInput = Input(type: .currency, placeholder: "0,00")
  private let rateTitle = WalletViews.caption("wallet.transfer.rateUsed".localized)
  private let rateValue = WalletViews.big("—", size: 18)
  private let rateNote = WalletViews.label(nil, Fonts.textXS, Colors.gray500, lines: 0)
  private lazy var dateField = dateInput()
  /// Once the user types the received amount, it is never overwritten by the suggestion.
  private var receivedEdited = false
  private var prefillSent: Int?

  init(from: WalletTransferSide, to: WalletTransferSide, sentMinor: Int? = nil) {
    self.from = from
    self.to = to
    self.prefillSent = sentMinor
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = "wallet.transfer.title".localized
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.transfer.save".localized, for: .normal)

    for box in [fromBox, toBox] {
      box.contentHorizontalAlignment = .leading
      box.titleLabel?.numberOfLines = 2
      box.backgroundColor = Colors.gray200
      box.layer.cornerRadius = CornerRadius.large
      box.layer.borderWidth = 1
      box.layer.borderColor = Colors.gray300.cgColor
      box.contentEdgeInsets = UIEdgeInsets(top: Metrics.spacing2, left: Metrics.spacing4, bottom: Metrics.spacing2, right: Metrics.spacing2)
      box.heightAnchor.constraint(equalToConstant: 58).isActive = true
      box.showsMenuAsPrimaryAction = true
    }
    let swap = UIButton(type: .system)
    swap.setImage(UIImage(named: "lucide_arrowRightLeft")?.withRenderingMode(.alwaysTemplate), for: .normal)
    swap.tintColor = Colors.gray700
    swap.backgroundColor = .white
    swap.layer.cornerRadius = 18
    swap.layer.shadowColor = UIColor.black.cgColor
    swap.layer.shadowOpacity = 0.08
    swap.layer.shadowRadius = 6
    swap.layer.shadowOffset = CGSize(width: 0, height: 2)
    swap.accessibilityLabel = "wallet.transfer.swap".localized
    swap.widthAnchor.constraint(equalToConstant: 36).isActive = true
    swap.heightAnchor.constraint(equalToConstant: 36).isActive = true
    swap.addTarget(self, action: #selector(didTapSwap), for: .touchUpInside)
    let sides = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [fromBox, swap, toBox])
    sides.alignment = .center
    fromBox.widthAnchor.constraint(equalTo: toBox.widthAnchor).isActive = true
    stack.addArrangedSubview(sides)

    sentInput.textField.addTarget(self, action: #selector(sentChanged), for: .editingChanged)
    receivedInput.textField.addTarget(self, action: #selector(receivedChanged), for: .editingChanged)
    sentInput.addDoneButtonToolbar()
    receivedInput.addDoneButtonToolbar()
    stack.addArrangedSubview(field("wallet.transfer.youSend".localized, sentInput))
    stack.addArrangedSubview(field("wallet.transfer.youGet".localized, receivedInput))
    stack.addArrangedSubview(WalletViews.card([rateTitle, rateValue, rateNote], spacing: Metrics.spacing2))
    stack.addArrangedSubview(field("wallet.transfer.date".localized, dateField))

    configureSides()
    if let prefillSent {
      sentInput.setCentsValue(prefillSent)
      sentChanged()
    }
    if let currency = walletCurrency {
      Task { [weak self] in
        _ = await ForeignCurrencyService.shared.latest(for: currency)
        await MainActor.run { self?.updateRate() }
      }
    }
  }

  private var walletUuid: String? {
    if case .wallet(let w) = from { return w }
    if case .wallet(let w) = to { return w }
    return nil
  }

  private var walletCurrency: String? { walletUuid.flatMap { service.wallet(uuid: $0)?.currency } }

  private func currency(of side: WalletTransferSide) -> String {
    switch side {
    case .main: return service.mainCurrency
    case .wallet(let w): return service.wallet(uuid: w)?.currency ?? service.mainCurrency
    }
  }

  private func name(of side: WalletTransferSide) -> String {
    switch side {
    case .main: return "wallet.balances.main".localized
    case .wallet(let w): return service.wallet(uuid: w)?.name ?? ""
    }
  }

  private func configureSides() {
    for (box, side, caption) in [(fromBox, from, "wallet.transfer.from"), (toBox, to, "wallet.transfer.to")] {
      let text = NSMutableAttributedString(
        string: caption.localized + "\n",
        attributes: [.font: Fonts.textXS.font, .foregroundColor: Colors.gray500])
      text.append(NSAttributedString(
        string: "\(name(of: side)) · \(ForeignCurrencyService.symbol(for: currency(of: side)))",
        attributes: [.font: Fonts(size: 15, weight: .bold).font, .foregroundColor: Colors.gray700]))
      box.setAttributedTitle(text, for: .normal)
    }
    // The wallet side can be any wallet.
    let wallets = service.wallets()
    let menu = UIMenu(children: wallets.map { w in
      UIAction(title: "\(w.name) · \(ForeignCurrencyService.symbol(for: w.currency))") { [weak self] _ in
        guard let self else { return }
        if case .wallet = self.from { self.from = .wallet(w.uuid) } else { self.to = .wallet(w.uuid) }
        self.configureSides()
      }
    })
    if case .wallet = from { fromBox.menu = menu; toBox.menu = nil } else { toBox.menu = menu; fromBox.menu = nil }
    sentInput.setCurrency(currency(of: from))
    receivedInput.setCurrency(currency(of: to))
    updateRate()
  }

  @objc private func didTapSwap() {
    swap(&from, &to)
    let sent = sentInput.centsValue
    let received = receivedInput.centsValue
    configureSides()
    sentInput.setCentsValue(received)
    receivedInput.setCentsValue(sent)
    updateRate()
  }

  @objc private func sentChanged() {
    if !receivedEdited, let suggestion = suggestedReceived() { receivedInput.setCentsValue(suggestion) }
    updateRate()
  }

  @objc private func receivedChanged() {
    receivedEdited = true
    updateRate()
  }

  /// The received amount at today's market rate. Selling dollars also applies the provider
  /// difference and fee saved for that currency (1.7.0); buying uses the market rate only.
  private func suggestedReceived() -> Int? {
    guard let currency = walletCurrency, let quote = ForeignCurrencyService.shared.cachedLatest(for: currency),
          sentInput.centsValue > 0 else { return nil }
    if case .wallet = from {
      return FxConversion.convert(
        fxAmount: sentInput.centsValue, currency: currency, rateMicros: quote.rateMicros,
        appCurrency: service.mainCurrency,
        feeBps: AddTransactionModalView.savedProviderFeeBps(for: currency),
        spreadMicros: AddTransactionModalView.savedProviderDiffMicros(for: currency))
    }
    // Reais → dollars: sent ÷ rate.
    let mainDigits = CurrencyUtils.fractionDigits(for: service.mainCurrency)
    let walletDigits = CurrencyUtils.fractionDigits(for: currency)
    let value = Decimal(sentInput.centsValue) * Decimal(FxMath.microsPerUnit) / Decimal(quote.rateMicros)
      * pow(10, walletDigits) / pow(10, mainDigits)
    return FxMath.roundHalfEven(value)
  }

  private func updateRate() {
    guard let currency = walletCurrency else { return }
    let mainMinor = isMainFrom ? sentInput.centsValue : receivedInput.centsValue
    let walletMinor = isMainFrom ? receivedInput.centsValue : sentInput.centsValue
    if let rate = FxMath.impliedRateMicros(
      typedAmount: mainMinor, fxAmount: walletMinor,
      fxDigits: CurrencyUtils.fractionDigits(for: currency),
      baseDigits: CurrencyUtils.fractionDigits(for: service.mainCurrency)) {
      rateValue.text = ForeignCurrencyService.rateText(rateMicros: rate, currency: currency, appCurrency: service.mainCurrency)
    } else {
      rateValue.text = "—"
    }
    var note = "wallet.transfer.rateNote".localized
    if let quote = ForeignCurrencyService.shared.cachedLatest(for: currency) {
      note += " " + "wallet.transfer.marketNow".localized(
        AddTransactionModalView.plainRate(quote.rateMicros), ForeignCurrencyService.sourceText(quote))
    }
    rateNote.text = note
  }

  private var isMainFrom: Bool { if case .main = from { return true } else { return false } }

  override func didTapSave() {
    view.endEditing(true)
    guard sentInput.centsValue > 0, receivedInput.centsValue > 0 else {
      return showError("wallet.transfer.amountsMissing".localized)
    }
    do {
      try service.transfer(from: from, to: to, sentMinor: sentInput.centsValue,
                           receivedMinor: receivedInput.centsValue, date: noon(date(from: dateField)))
      dismiss(animated: true)
    } catch {
      logError("[Wallet] transfer failed: \(error)")
      showError("wallet.form.failed".localized)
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
    type: .picker(values: TransactionCategory.allCases.filter { ![.creditCard, .transfer].contains($0) }.map(\.key)),
    placeholder: "addTransactionModal.input.category".localized, icon: UIImage(named: "tag"), iconPosition: .left)
  private let amountInput = Input(type: .currency, placeholder: "0,00")
  private lazy var dateField = dateInput()

  init(walletUuid: String, kind: WalletEntryKind) {
    self.walletUuid = walletUuid
    self.kind = kind
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    let wallet = service.wallet(uuid: walletUuid)
    titleLabel.text = (kind == .income ? "wallet.entry.newIncome" : "wallet.entry.newExpense").localized(wallet?.name ?? "")
    titleLabel.applyStyle()
    saveButton.setTitle("wallet.save".localized, for: .normal)
    amountInput.setCurrency(wallet?.currency ?? "USD")
    amountInput.addDoneButtonToolbar()
    stack.addArrangedSubview(titleInput)
    stack.addArrangedSubview(categoryInput)
    let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [amountInput, dateField])
    row.distribution = .fillEqually
    stack.addArrangedSubview(row)
    stack.addArrangedSubview(WalletViews.label(
      (kind == .income ? "wallet.entry.incomeNote" : "wallet.entry.expenseNote").localized(wallet?.currency ?? ""),
      Fonts.textXS, Colors.gray500, lines: 0))
  }

  override func didTapSave() {
    view.endEditing(true)
    guard amountInput.centsValue > 0 else { return showError("wallet.transfer.amountsMissing".localized) }
    let category = TransactionCategory.allCases.first { $0.description == categoryInput.textField.text }?.key
    let title = titleInput.textField.text?.trimmingCharacters(in: .whitespaces)
    let when = noon(date(from: dateField))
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
      showError("wallet.form.failed".localized)
    }
  }
}
