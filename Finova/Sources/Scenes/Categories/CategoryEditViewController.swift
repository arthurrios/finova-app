//
//  CategoryEditViewController.swift
//  Finova
//
//  Create a category, or edit one (rename, icon, colour; a default can be reset). Pushed from the
//  category picker and from Settings → Categories.
//

import UIKit

/// The icons a category or a tag can take. Static on purpose: the tag icon list must not change
/// when the user adds a category.
enum CategoryIconLibrary {
    static let assetNames: [String] = {
        var seen = Set<String>()
        let defaults = BuiltInCategory.allCases.map(\.defaultIconName)
        return (defaults + extraAssetNames).filter { UIImage(named: $0) != nil && seen.insert($0).inserted }
    }()

    /// Lucide icons added for user categories (2.0). Missing assets are skipped above.
    static let extraAssetNames: [String] = [
        "lucide_iconPets", "lucide_iconKids", "lucide_iconCar", "lucide_iconHome", "lucide_iconCoffee",
        "lucide_iconGames", "lucide_iconMusic", "lucide_iconBooks", "lucide_iconPhone", "lucide_iconGym",
        "lucide_iconBeauty", "lucide_iconBar", "lucide_iconBike", "lucide_iconPlant", "lucide_iconTools",
        "lucide_iconBaby", "lucide_iconGiftCard", "lucide_iconParking", "lucide_iconFuel",
        "lucide_iconLaundry", "lucide_iconStreaming", "lucide_iconTicket", "lucide_iconMedicine",
        "lucide_iconWork",
    ]
}

final class CategoryEditViewController: UIViewController, UITextFieldDelegate,
    UICollectionViewDataSource, UICollectionViewDelegate {

    enum Mode: Equatable {
        case create
        case edit(TransactionCategory)
    }

    private let mode: Mode
    private let onSave: (TransactionCategory) -> Void
    private let catalog: CategoryCatalog

    private var selectedIcon: String
    private var selectedColor: Int?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let preview = UIImageView()
    private let nameField = UITextField()
    private let counterLabel = UILabel()
    private let errorLabel = UILabel()
    private let errorAction = UIButton(type: .system)
    private var colorButtons: [UIButton] = []
    private lazy var iconGrid: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 44, height: 44)
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 6
        let grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        grid.backgroundColor = .clear
        grid.isScrollEnabled = false
        grid.dataSource = self
        grid.delegate = self
        grid.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "icon")
        return grid
    }()
    private var gridHeight: NSLayoutConstraint?
    private var hiddenDuplicate: TransactionCategory?
    /// "Name in <phone language>": the user's own fix for a machine translation (plan §3.4). Only
    /// built when the name is not already in the phone's language.
    private let overrideField = UITextField()
    private var offersOverride = false

    init(mode: Mode, catalog: CategoryCatalog = .shared, onSave: @escaping (TransactionCategory) -> Void = { _ in }) {
        self.mode = mode
        self.catalog = catalog
        self.onSave = onSave
        if case .edit(let category) = mode {
            let entry = catalog.entry(for: category)
            selectedIcon = catalog.iconName(for: category)
            selectedColor = entry?.colorIndex
        } else {
            selectedIcon = CategoryIconLibrary.assetNames.first ?? "lucide_iconDollar"
            selectedColor = nil
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var editedCategory: TransactionCategory? {
        if case .edit(let category) = mode { return category }
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.gray100
        title = editedCategory == nil ? "categories.new.title".localized : "categories.edit.title".localized
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "categories.save".localized, style: .done, target: self, action: #selector(saveTapped))
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        }
        buildLayout()
        if let category = editedCategory {
            // The typed name, never the translated one: saving must not store a translation as
            // if the user had typed it.
            nameField.text = catalog.entry(for: category).flatMap { CategoryNameTranslation.source(of: $0)?.text }
                ?? category.displayName
        }
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if editedCategory == nil { nameField.becomeFirstResponder() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gridHeight?.constant = iconGrid.collectionViewLayout.collectionViewContentSize.height
    }

    // MARK: - Layout

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = Metrics.spacing2
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing4),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing8),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
        ])

        preview.contentMode = .scaleAspectFit
        preview.translatesAutoresizingMaskIntoConstraints = false
        let previewBox = UIView()
        previewBox.backgroundColor = .white
        previewBox.layer.cornerRadius = 20
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(preview)
        let previewRow = UIView()
        previewRow.addSubview(previewBox)
        NSLayoutConstraint.activate([
            previewBox.widthAnchor.constraint(equalToConstant: 72),
            previewBox.heightAnchor.constraint(equalToConstant: 72),
            previewBox.centerXAnchor.constraint(equalTo: previewRow.centerXAnchor),
            previewBox.topAnchor.constraint(equalTo: previewRow.topAnchor),
            previewBox.bottomAnchor.constraint(equalTo: previewRow.bottomAnchor, constant: -Metrics.spacing2),
            preview.centerXAnchor.constraint(equalTo: previewBox.centerXAnchor),
            preview.centerYAnchor.constraint(equalTo: previewBox.centerYAnchor),
            preview.widthAnchor.constraint(equalToConstant: 36),
            preview.heightAnchor.constraint(equalToConstant: 36),
        ])
        stack.addArrangedSubview(previewRow)

        stack.addArrangedSubview(sectionLabel("categories.edit.name".localized))
        nameField.font = Fonts.input.font
        nameField.adjustsFontForContentSizeCategory = true
        nameField.textColor = Colors.gray700
        nameField.placeholder = "categories.edit.name.placeholder".localized
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .done
        nameField.autocapitalizationType = .sentences
        nameField.delegate = self
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        counterLabel.font = Fonts.textXS.font
        counterLabel.textColor = Colors.gray500
        let nameRow = UIStackView(arrangedSubviews: [nameField, counterLabel])
        nameRow.spacing = Metrics.spacing2
        counterLabel.setContentHuggingPriority(.required, for: .horizontal)
        stack.addArrangedSubview(card(nameRow, height: Metrics.inputHeight))

        errorLabel.font = Fonts.textXS.font
        errorLabel.textColor = Colors.mainRed
        errorLabel.numberOfLines = 0
        errorAction.titleLabel?.font = Fonts.textXS.font
        errorAction.tintColor = Colors.mainMagenta
        errorAction.contentHorizontalAlignment = .leading
        errorAction.addTarget(self, action: #selector(showHiddenDuplicate), for: .touchUpInside)
        stack.addArrangedSubview(errorLabel)
        stack.addArrangedSubview(errorAction)

        if let builtIn = editedCategory?.builtIn {
            let hint = UILabel()
            hint.font = Fonts.textXS.font
            hint.textColor = Colors.gray500
            hint.numberOfLines = 0
            hint.text = String(format: "categories.edit.defaultName.format".localized, builtIn.localizedName)
            stack.addArrangedSubview(hint)
        }

        if let category = editedCategory, let entry = catalog.entry(for: category),
           CategoryNameTranslation.offersOverride(for: entry) {
            offersOverride = true
            let language = Locale.current.language
            let languageName = Locale.current.localizedString(forIdentifier: language.minimalIdentifier)
                ?? language.minimalIdentifier
            stack.addArrangedSubview(sectionLabel(String(format: "categories.edit.nameIn.format".localized, languageName)))
            overrideField.font = Fonts.input.font
            overrideField.adjustsFontForContentSizeCategory = true
            overrideField.textColor = Colors.gray700
            overrideField.clearButtonMode = .whileEditing
            overrideField.returnKeyType = .done
            overrideField.delegate = self
            // The automatic result, ignoring any fix, so the placeholder shows what clearing the
            // field gives back.
            if let source = CategoryNameTranslation.source(of: entry) {
                overrideField.placeholder = CategoryNameTranslation.displayName(
                    for: entry, text: source.text, isEnabled: true, ignoringOverride: true)
            }
            overrideField.text = TagTranslationCache.shared.override(
                forTagId: CategoryNameTranslation.cacheId(category), language: language.minimalIdentifier)
            stack.addArrangedSubview(card(overrideField, height: Metrics.inputHeight))
            let overrideHint = UILabel()
            overrideHint.font = Fonts.textXS.font
            overrideHint.textColor = Colors.gray500
            overrideHint.numberOfLines = 0
            overrideHint.text = "categories.edit.nameIn.hint".localized
            stack.addArrangedSubview(overrideHint)
        }

        stack.addArrangedSubview(sectionLabel("categories.edit.color".localized))
        let swatches = UIStackView()
        swatches.spacing = Metrics.spacing2
        swatches.distribution = .equalSpacing
        let palette: [UIColor] = [Colors.mainMagenta] + AllocationTagPalette.entries.map(\.ink)
        for (index, color) in palette.enumerated() {
            let button = UIButton(type: .custom)
            button.backgroundColor = color
            button.layer.cornerRadius = 14
            button.tag = index - 1
            button.accessibilityLabel = index == 0
                ? "categories.edit.color.default".localized : AllocationTagPalette.entries[index - 1].name
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            button.addTarget(self, action: #selector(colorTapped(_:)), for: .touchUpInside)
            colorButtons.append(button)
            swatches.addArrangedSubview(button)
        }
        stack.addArrangedSubview(card(swatches, height: 52))

        stack.addArrangedSubview(sectionLabel("categories.edit.icon".localized))
        iconGrid.translatesAutoresizingMaskIntoConstraints = false
        let gridHeight = iconGrid.heightAnchor.constraint(equalToConstant: 200)
        gridHeight.isActive = true
        self.gridHeight = gridHeight
        stack.addArrangedSubview(card(iconGrid, height: nil))

        if editedCategory?.isBuiltIn == true {
            let reset = UIButton(type: .system)
            reset.setTitle("categories.edit.reset".localized, for: .normal)
            reset.titleLabel?.font = Fonts.textSM.font
            reset.tintColor = Colors.mainMagenta
            reset.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
            stack.setCustomSpacing(Metrics.spacing5, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(reset)
        }
    }

    private func sectionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        return label
    }

    private func card(_ content: UIView, height: CGFloat?) -> UIView {
        let box = UIView()
        box.backgroundColor = .white
        box.layer.cornerRadius = CornerRadius.extraLarge
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: Metrics.spacing4),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -Metrics.spacing4),
            content.topAnchor.constraint(equalTo: box.topAnchor, constant: Metrics.spacing3),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -Metrics.spacing3),
        ])
        if let height { box.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true }
        return box
    }

    // MARK: - State

    private var tint: UIColor {
        guard let index = selectedColor, AllocationTagPalette.entries.indices.contains(index) else {
            return Colors.mainMagenta
        }
        return AllocationTagPalette.entries[index].ink
    }

    private func refresh() {
        preview.image = UIImage(named: selectedIcon)?.withRenderingMode(.alwaysTemplate)
        preview.tintColor = tint
        for button in colorButtons {
            let isOn = (button.tag == -1 && selectedColor == nil) || button.tag == selectedColor
            button.layer.borderWidth = isOn ? 3 : 0
            button.layer.borderColor = UIColor.white.cgColor
            button.layer.shadowColor = button.backgroundColor?.cgColor
            button.layer.shadowOpacity = isOn ? 1 : 0
            button.layer.shadowRadius = 0
            button.layer.shadowOffset = .zero
            button.transform = isOn ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
            button.accessibilityTraits = isOn ? [.button, .selected] : .button
        }
        let count = nameField.text?.count ?? 0
        counterLabel.text = count >= CategoryCatalog.maxNameLength - 4 ? "\(count)/\(CategoryCatalog.maxNameLength)" : nil
        iconGrid.reloadData()
        validate(showEmpty: false)
    }

    @discardableResult
    private func validate(showEmpty: Bool) -> String? {
        hiddenDuplicate = nil
        errorAction.isHidden = true
        switch catalog.validateName(nameField.text ?? "", editing: editedCategory) {
        case .success(let name):
            errorLabel.text = nil
            errorLabel.isHidden = true
            return name
        case .failure(let error):
            switch error {
            case .emptyName:
                errorLabel.text = showEmpty ? "categories.error.empty".localized : nil
            case .nameTooLong:
                errorLabel.text = "categories.error.tooLong".localized
            case .duplicateName(let existing, let isHidden):
                errorLabel.text = isHidden
                    ? "categories.error.duplicateHidden".localized : "categories.error.duplicate".localized
                if isHidden {
                    hiddenDuplicate = existing
                    errorAction.setTitle("categories.error.showAgain".localized, for: .normal)
                    errorAction.isHidden = false
                }
            default:
                errorLabel.text = nil
            }
            errorLabel.isHidden = errorLabel.text == nil
            return nil
        }
    }

    // MARK: - Actions

    @objc private func nameChanged() { refresh() }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                   replacementString string: String) -> Bool {
        let current = textField.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        return current.replacingCharacters(in: swiftRange, with: string).count <= CategoryCatalog.maxNameLength
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc private func colorTapped(_ sender: UIButton) {
        selectedColor = sender.tag < 0 ? nil : sender.tag
        refresh()
    }

    @objc private func resetTapped() {
        guard let builtIn = editedCategory?.builtIn else { return }
        nameField.text = builtIn.localizedName
        selectedIcon = builtIn.defaultIconName
        selectedColor = nil
        refresh()
    }

    @objc private func showHiddenDuplicate() {
        guard let hidden = hiddenDuplicate else { return }
        try? catalog.setHidden(hidden, false)
        onSave(hidden)
        close()
    }

    @objc private func saveTapped() {
        guard let name = validate(showEmpty: true) else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        do {
            let iconForStore: String?
            if let builtIn = editedCategory?.builtIn, selectedIcon == builtIn.defaultIconName {
                iconForStore = nil
            } else {
                iconForStore = selectedIcon
            }
            if let category = editedCategory {
                try catalog.update(category, name: name, iconAsset: iconForStore, colorIndex: selectedColor)
                commitOverrideIfNeeded(for: category)
                onSave(category)
            } else {
                let category = try catalog.create(name: name, iconAsset: iconForStore, colorIndex: selectedColor)
                onSave(category)
            }
            close()
        } catch CategoryError.limitReached {
            errorLabel.text = "categories.error.limit".localized
            errorLabel.isHidden = false
        } catch {
            errorLabel.text = "categories.error.save".localized
            errorLabel.isHidden = false
        }
    }

    /// Writes the "Name in <language>" fix. Device-local, like tag fixes. Empty clears it and hands
    /// the name back to the translation pass.
    private func commitOverrideIfNeeded(for category: TransactionCategory) {
        guard offersOverride else { return }
        let id = CategoryNameTranslation.cacheId(category)
        let target = Locale.current.language.minimalIdentifier
        let typed = (overrideField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != (TagTranslationCache.shared.override(forTagId: id, language: target) ?? "") else { return }
        TagTranslationCache.shared.setOverride(typed.isEmpty ? nil : typed, forTagId: id, language: target)
        NotificationCenter.default.post(name: .categoriesDidChange, object: nil)
    }

    private func close() {
        if navigationController?.viewControllers.first === self {
            dismiss(animated: true)
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    // MARK: - Icon grid

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        CategoryIconLibrary.assetNames.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "icon", for: indexPath)
        let asset = CategoryIconLibrary.assetNames[indexPath.item]
        let imageView: UIImageView
        if let existing = cell.contentView.subviews.first as? UIImageView {
            imageView = existing
        } else {
            imageView = UIImageView()
            imageView.contentMode = .scaleAspectFit
            imageView.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: cell.contentView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 24),
                imageView.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        imageView.image = UIImage(named: asset)?.withRenderingMode(.alwaysTemplate)
        let isOn = asset == selectedIcon
        imageView.tintColor = isOn ? tint : Colors.gray600
        cell.contentView.backgroundColor = isOn ? tint.withAlphaComponent(0.12) : .clear
        cell.contentView.layer.cornerRadius = CornerRadius.large
        cell.accessibilityTraits = isOn ? [.button, .selected] : .button
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        selectedIcon = CategoryIconLibrary.assetNames[indexPath.item]
        refresh()
    }
}
