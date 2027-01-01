//
//  AddCreditCardViewModel.swift
//  Finova
//

import Foundation

final class AddCreditCardViewModel {
    private let cardRepo = CreditCardRepository()
    private let creditCardService = CreditCardService()
    var cardToEdit: CreditCard?

    var isEditMode: Bool { cardToEdit != nil }

    // MARK: - The card's account

    private let wallets = WalletService.shared

    /// The main account first, then the wallets a card can belong to. Empty when there is no choice.
    lazy var accounts: [(id: String, name: String)] = {
        let open = wallets.cardWallets
        guard !open.isEmpty else { return [] }
        return [(WalletService.mainAccountId, wallets.mainAccountName)] + open.map { ($0.uuid, $0.name) }
    }()

    var savedAccount: String {
        cardToEdit?.id.map(wallets.account(ofCard:)) ?? WalletService.mainAccountId
    }

    /// "From the statement due Feb 10. Earlier ones stay in Main.", when `account` is another one.
    func moveNote(to account: String) -> String? {
        guard let id = cardToEdit?.id, account != savedAccount else { return nil }
        guard let due = wallets.firstOpenStatement(ofCard: id).due else { return "addCreditCard.account.next".localized }
        let old = accounts.first { $0.id == savedAccount }?.name ?? wallets.mainAccountName
        return "addCreditCard.account.from".localized(WalletText.shortDate(Int(due.timeIntervalSince1970)), old)
    }

    private func saveAccount(_ account: String?, card id: Int, isNew: Bool) -> Bool {
        guard let account, accounts.contains(where: { $0.id == account }), isNew || account != savedAccount else { return true }
        do { try wallets.setAccount(account, ofCard: id, isNew: isNew); return true } catch { return false }
    }

    func saveCard(
        name: String, lastFour: String, brandIndex: Int,
        closingDay: Int, dueDay: Int, creditLimit: Int?,
        cardColor: CardColor, isDefault: Bool, account: String? = nil
    ) -> Bool {
        guard let uid = AuthenticationManager.shared.currentUser?.uid else { return false }
        guard !name.isEmpty, lastFour.count == 4, closingDay >= 1, closingDay <= 28, dueDay >= 1, dueDay <= 28 else { return false }

        let brand = CardBrand.allCases[brandIndex]

        if isDefault {
            _ = cardRepo.clearDefault(userId: uid)
        }

        if var existing = cardToEdit {
            let datesChanged = existing.closingDay != closingDay || existing.dueDay != dueDay

            existing.name = name
            existing.lastFourDigits = lastFour
            existing.cardBrand = brand
            existing.closingDay = closingDay
            existing.dueDay = dueDay
            existing.creditLimit = creditLimit
            existing.cardColor = cardColor
            existing.isDefault = isDefault

            let updated = cardRepo.updateCard(existing)

            // Recalculate unpaid statement dates and reassign transactions when closing/due day changed
            if updated && datesChanged {
                creditCardService.recalculateStatementDatesForCard(
                    existing,
                    userId: uid,
                    transactionRepo: TransactionRepository()
                )
            }

            if updated, let id = existing.id { return saveAccount(account, card: id, isNew: false) }
            return updated
        } else {
            let card = CreditCard(
                id: nil, name: name, lastFourDigits: lastFour,
                cardBrand: brand, closingDay: closingDay, dueDay: dueDay,
                creditLimit: creditLimit, cardColor: cardColor,
                userId: uid, isDeleted: false, isDefault: isDefault,
                createdAt: Date(), updatedAt: Date()
            )
            guard let id = cardRepo.insertCard(card) else { return false }
            return saveAccount(account, card: id, isNew: true)
        }
    }
}
