//
//  TransactionTypeSelector.swift
//  FinanceApp
//
//  Created by Arthur Rios on 20/05/25.
//

import Foundation
import UIKit

public protocol TransactionTypeSelectorDelegate: AnyObject {
    func transactionTypeSelectorDidSelect(_ selector: TransactionTypeSelector)
}

public class TransactionTypeSelector: UIView {
    weak var delegate: TransactionTypeSelectorDelegate?
    
    enum Variant {
        case normal
        case selected
        case unselected
    }
    
    var transactionType: TransactionType = .income
    /// The third choice, money between Personal and a family group: a door to its own sheet, never selected.
    private(set) var isTransfer = false
    var variant: Variant = .normal {
        didSet {
            updateStyle()
        }
    }
    
    private let containerView: UIView = {
        let view = UIView()
        view.layer.cornerRadius = CornerRadius.large
        view.clipsToBounds = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private let label: UILabel = {
        let label = UILabel()
        label.font = Fonts.buttonSM.font
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    private let arrowUpImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "arrowUp")
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    
    private let arrowDownImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "arrowDown")
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    
    private lazy var contentStackView = UIStackView(axis: .horizontal, spacing: Metrics.spacing1, alignment: .center, arrangedSubviews: [label, arrowUpImageView, arrowDownImageView])
    
    init(transactionType: TransactionType = .income) {
        super.init(frame: .zero)
        self.transactionType = transactionType
        setupView()
    }
    
    static func transfer() -> TransactionTypeSelector {
        let selector = TransactionTypeSelector()
        selector.isTransfer = true
        selector.updateStyle()
        return selector
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(containerView)
        containerView.addSubview(contentStackView)
        
        let tapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tapGestureRecognizer)
        updateStyle()
        setupConstraints()
    }
    
    private func setupConstraints() {
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
            
            containerView.topAnchor.constraint(equalTo: topAnchor),
            containerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: bottomAnchor),
            
            contentStackView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            contentStackView.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
            
            arrowUpImageView.heightAnchor.constraint(equalToConstant: Metrics.arrowSize),
            arrowUpImageView.widthAnchor.constraint(equalToConstant: Metrics.arrowSize),
            
            arrowDownImageView.heightAnchor.constraint(equalToConstant: Metrics.arrowSize),
            arrowDownImageView.widthAnchor.constraint(equalToConstant: Metrics.arrowSize)
        ])
    }
    
    private func updateStyle() {
        if isTransfer {
            containerView.backgroundColor = Colors.lowMagenta
            containerView.layer.borderWidth = 1
            containerView.dynamicBorderColor = Colors.mainMagenta
            label.text = "family.transfer.type".localized
            label.textColor = Colors.accentText
            arrowUpImageView.image = UIImage(named: "lucide_arrowRightLeft")?.withRenderingMode(.alwaysTemplate)
            arrowUpImageView.tintColor = Colors.accentText
            arrowDownImageView.isHidden = true
            return
        }
        switch (transactionType, variant) {
        case (.income, .normal):
            containerView.backgroundColor = Colors.lightGreen
            containerView.layer.borderWidth = 1
            containerView.dynamicBorderColor = Colors.mainGreen
            
            label.text = "addTransactionModal.income".localized
            label.textColor = Colors.mainGreen

            arrowDownImageView.isHidden = true
            
            arrowUpImageView.tintColor = Colors.mainGreen
        case (.income, .selected):
            containerView.backgroundColor = Colors.positiveFill
            containerView.layer.borderWidth = 0
            
            label.text = "addTransactionModal.income".localized
            label.textColor = Colors.textOnColor
            
            arrowDownImageView.isHidden = true
            
            arrowUpImageView.tintColor = Colors.textOnColor
        case (.income, .unselected):
            containerView.backgroundColor = Colors.gray200
            containerView.layer.borderWidth = 0
            
            label.text = "addTransactionModal.income".localized
            label.textColor = Colors.mainGreen
            
            arrowDownImageView.isHidden = true
            
            arrowUpImageView.tintColor = Colors.mainGreen
        case (.expense, .normal):
            containerView.backgroundColor = Colors.lightRed
            containerView.layer.borderWidth = 1
            containerView.dynamicBorderColor = Colors.mainRed
            
            label.text = "addTransactionModal.expense".localized
            label.textColor = Colors.mainRed
            
            arrowUpImageView.isHidden = true
            
            arrowDownImageView.tintColor = Colors.mainRed
        case (.expense, .selected):
            containerView.backgroundColor = Colors.negativeFill
            containerView.layer.borderWidth = 0
            
            label.text = "addTransactionModal.expense".localized
            label.textColor = Colors.textOnColor
            
            arrowUpImageView.isHidden = true
            
            arrowDownImageView.tintColor = Colors.textOnColor
        case (.expense, .unselected):
            containerView.backgroundColor = Colors.gray200
            containerView.layer.borderWidth = 0
            
            label.text = "addTransactionModal.expense".localized
            label.textColor = Colors.mainRed
            
            arrowUpImageView.isHidden = true
            
            arrowDownImageView.tintColor = Colors.mainRed
        }
    }
    
    @objc
    private func handleTap() {
        if variant != .selected {
            Haptics.play(.selection)
            containerView.microPop()
        }
        delegate?.transactionTypeSelectorDidSelect(self)
    }
    
    /// Same as a tap. The micro-interactions tour uses it to replay the chip.
    func simulateTap() {
        handleTap()
    }

    func setSibilingSelected() {
        variant = .unselected
    }
    
    func setNoneSelected() {
        variant = .normal
    }
}
