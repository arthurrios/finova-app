//
//  CreditCardsViewController.swift
//  Finova
//

import UIKit

final class CreditCardsViewController: UIViewController {
    let contentView: CreditCardsView
    private let viewModel: CreditCardsViewModel
    weak var flowDelegate: CreditCardsFlowDelegate?

    init(contentView: CreditCardsView, viewModel: CreditCardsViewModel, flowDelegate: CreditCardsFlowDelegate) {
        self.contentView = contentView
        self.viewModel = viewModel
        self.flowDelegate = flowDelegate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setup()
        viewModel.loadCards()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.loadCards()
        contentView.setAddLocked(FamilySpace.isLimited() || !GroupWriteGate.allows(.create(.cards)))
    }

    private func setup() {
        view.addSubview(contentView)
        setupContentViewToBounds(contentView: contentView, respectingSafeArea: false)
        contentView.delegate = self
        viewModel.delegate = self
    }
}

extension CreditCardsViewController: CreditCardsViewDelegate {
    func didTapBack() {
        flowDelegate?.dismissCreditCards()
    }

    func didTapAdd() {
        // A limited person may start a month of a shared card, never a new card.
        if FamilySpace.isLimited() {
            return GroupsUI.showDenied(.noPermission, action: .create(.cards), group: ActiveSpace.shared.currentGroup, from: self)
        }
        guard GroupLockedAction.ensure(.create(.cards), from: self) else { return }
        flowDelegate?.navigateToAddCreditCard()
    }

    func didTapCard(_ card: CreditCard) {
        // A card the owner shared: their own purchases, nothing to edit.
        if FamilySpace.isLimited() {
            navigationController?.pushViewController(FamilyCardViewController(card: card), animated: true)
            return
        }
        guard GroupLockedAction.ensure(.cards, id: card.id, delete: false, from: self) else { return }
        flowDelegate?.navigateToEditCreditCard(card)
    }

    func didTapDeleteCard(_ card: CreditCard) {
        guard GroupLockedAction.ensure(.cards, id: card.id, delete: true, from: self) else { return }
        showConfirmation(
            title: "creditCards.delete.title".localized,
            message: "creditCards.delete.message".localized,
            onOk: { [weak self] in
                guard let self else { return }
                LoadingManager.shared.showLoading(on: self)
                self.viewModel.deleteCard(card) { deleted in
                    LoadingManager.shared.hideLoading()
                    if deleted { Haptics.play(.deleted) }
                }
            }
        )
    }
}

extension CreditCardsViewController: CreditCardsViewModelDelegate {
    func didLoadCards(_ cards: [CreditCard]) {
        contentView.reloadCards(cards)
    }
}
