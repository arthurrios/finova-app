//
//  ViewControllersFactory.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

final class ViewControllersFactory: ViewControllersFactoryProtocol {

    // MARK: - Shared Repository Instances
    let transactionRepository = TransactionRepository()

    func makeRegisterViewController(flowDelegate: any RegisterFlowDelegate) -> RegisterViewController
    {
        let contentView = RegisterView()
        let viewModel = RegisterViewModel()
        let viewController = RegisterViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }
    
    func makeAddTransactionModalViewController(flowDelegate: any AddTransactionModalFlowDelegate)
    -> AddTransactionModalViewController
    {
        let contentView = AddTransactionModalView()
        let viewModel = AddTransactionModalViewModel()
        let viewController = AddTransactionModalViewController(
            contentView: contentView, flowDelegate: flowDelegate, viewModel: viewModel)
        SaveFeedbackFlowDelegate.install(on: viewController)
        return viewController
    }
    
    func makeEditTransactionModalViewController(
        transaction: Transaction,
        flowDelegate: AddTransactionModalFlowDelegate
    ) -> AddTransactionModalViewController {
        let viewController = AddTransactionModalViewController.forEdit(
            transaction: transaction,
            flowDelegate: flowDelegate
        )
        SaveFeedbackFlowDelegate.install(on: viewController)
        return viewController
    }
    
    func makeSplashViewController(flowDelegate: SplashFlowDelegate) -> SplashViewController {
        let contentView = SplashView()
        let viewController = SplashViewController(contentView: contentView, flowDelegate: flowDelegate)
        return viewController
    }
    
    func makeLoginViewController(flowDelegate: LoginFlowDelegate) -> LoginViewController {
        let contentView = LoginView()
        let viewModel = LoginViewModel()
        let viewController = LoginViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }
    
    func makeDashboardViewController(flowDelegate: DashboardFlowDelegate) -> DashboardViewController {
        let contentView = DashboardView()
        let viewModel = DashboardViewModel()
        let viewController = DashboardViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }
    
    func makeBudgetsViewController(flowDelegate: BudgetsFlowDelegate, date: Date?)
    -> BudgetsViewController
    {
        let contentView = BudgetsView()
        let viewModel = BudgetsViewModel(initialDate: date)
        let viewController = BudgetsViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }
    
    func makeProfileViewController(flowDelegate: ProfileFlowDelegate) -> ProfileViewController {
        let contentView = ProfileView()
        let viewModel = ProfileViewModel()
        let viewController = ProfileViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }

    func makeSettingsViewController(flowDelegate: SettingsFlowDelegate) -> SettingsViewController {
        let contentView = SettingsView()
        let viewModel = SettingsViewModel()
        let viewController = SettingsViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }
    
    func makeTransactionDetailsViewController(
        flowDelegate: TransactionDetailsFlowDelegate,
        transaction: Transaction
    ) -> TransactionDetailsViewController {
        let contentView = TransactionDetailsView()
        let viewModel = TransactionDetailsViewModel(
            transactionRepository: transactionRepository,
            transaction: transaction
        )
        let viewController = TransactionDetailsViewController(
            contentView: contentView,
            viewModel: viewModel,
            flowDelegate: flowDelegate
        )
        return viewController
    }
    
    func makeEarlyPaymentViewController(
        flowDelegate: EarlyPaymentFlowDelegate,
        transaction: Transaction
    ) -> EarlyPaymentViewController {
        let contentView = EarlyPaymentView()
        let viewModel = EarlyPaymentViewModel(transaction: transaction)
        let viewController = EarlyPaymentViewController(
            contentView: contentView,
            viewModel: viewModel,
            flowDelegate: flowDelegate
        )
        return viewController
    }

    func makeNotificationSettingsViewController(
        flowDelegate: NotificationSettingsFlowDelegate
    ) -> NotificationSettingsViewController {
        let contentView = NotificationSettingsView()
        let viewModel = NotificationSettingsViewModel()
        let viewController = NotificationSettingsViewController(
            contentView: contentView,
            viewModel: viewModel,
            flowDelegate: flowDelegate
        )
        return viewController
    }
    
    func makeCloudSyncSettingsViewController(
        flowDelegate: CloudSyncSettingsFlowDelegate
    ) -> CloudSyncSettingsViewController {
        CloudSyncSettingsViewController(
            contentView: CloudSyncSettingsView(),
            viewModel: CloudSyncSettingsViewModel(),
            flowDelegate: flowDelegate
        )
    }

    func makeNotificationHistoryViewController(
        flowDelegate: NotificationHistoryFlowDelegate
    ) -> NotificationHistoryViewController {
        let contentView = NotificationHistoryView()
        let viewModel = NotificationHistoryViewModel()
        let viewController = NotificationHistoryViewController(
            contentView: contentView,
            viewModel: viewModel,
            flowDelegate: flowDelegate
        )
        return viewController
    }
    
    func makeCreditCardsViewController(flowDelegate: CreditCardsFlowDelegate) -> CreditCardsViewController {
        let contentView = CreditCardsView()
        let viewModel = CreditCardsViewModel()
        let viewController = CreditCardsViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }

    func makeAddCreditCardViewController(flowDelegate: AddCreditCardFlowDelegate, cardToEdit: CreditCard? = nil) -> AddCreditCardViewController {
        let contentView = AddCreditCardView()
        let viewModel = AddCreditCardViewModel()
        viewModel.cardToEdit = cardToEdit
        let viewController = AddCreditCardViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }

    func makeStatementDetailsViewController(flowDelegate: StatementDetailsFlowDelegate, statement: CreditCardStatement, card: CreditCard) -> StatementDetailsViewController {
        let contentView = StatementDetailsView()
        let viewModel = StatementDetailsViewModel(card: card, statement: statement)
        let viewController = StatementDetailsViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }

    func makeStatementPaymentViewController(flowDelegate: StatementPaymentFlowDelegate, statement: CreditCardStatement, card: CreditCard) -> StatementPaymentViewController {
        let contentView = StatementPaymentView()
        let viewModel = StatementPaymentViewModel(card: card, statement: statement)
        let viewController = StatementPaymentViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }

    func makeAllocationTagsViewController(flowDelegate: AllocationTagsFlowDelegate) -> AllocationTagsViewController {
        let contentView = AllocationTagsView()
        let viewModel = AllocationTagsViewModel()
        let viewController = AllocationTagsViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
        return viewController
    }

    func makeAllocationTagEditViewController(flowDelegate: AllocationTagEditFlowDelegate, tag: AllocationTag) -> AllocationTagEditViewController {
        let contentView = AllocationTagEditView()
        let viewController = AllocationTagEditViewController(
            contentView: contentView, tag: tag, flowDelegate: flowDelegate)
        return viewController
    }

    func makeAllocationTagCategoriesViewController(flowDelegate: AllocationTagCategoriesFlowDelegate, tag: AllocationTag) -> AllocationTagCategoriesViewController {
        let contentView = AllocationTagCategoriesView()
        let viewController = AllocationTagCategoriesViewController(
            contentView: contentView, tag: tag, flowDelegate: flowDelegate)
        return viewController
    }

    func makeImportHistoryViewController(flowDelegate: ImportFlowDelegate) -> ImportHistoryViewController {
        let contentView = ImportHistoryView()
        let viewModel = ImportHistoryViewModel()
        return ImportHistoryViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
    }

    func makeImportReviewViewController(
        flowDelegate: ImportFlowDelegate, file: LoadedFile, plan: ImportPlan
    ) -> ImportReviewViewController {
        let contentView = ImportReviewView()
        let viewModel = ImportReviewViewModel(file: file, plan: plan)
        return ImportReviewViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
    }

    func makeImportMappingViewController(
        flowDelegate: ImportFlowDelegate, file: LoadedFile, plan: ImportPlan
    ) -> ImportMappingViewController {
        let contentView = ImportMappingView()
        let viewModel = ImportMappingViewModel(file: file, plan: plan)
        return ImportMappingViewController(
            contentView: contentView, viewModel: viewModel, flowDelegate: flowDelegate)
    }

    // MARK: - Budget Allocation Details

    static func makeBudgetAllocationDetailsViewController(
        allocation: BudgetAllocation
    ) -> BudgetAllocationDetailsViewController {
        return BudgetAllocationDetailsViewController(allocation: allocation)
    }

    static func makeBudgetAllocationDetailsViewController(
        unallocatedSpending: UnallocatedCategorySpending
    ) -> BudgetAllocationDetailsViewController {
        return BudgetAllocationDetailsViewController(unallocatedSpending: unallocatedSpending)
    }

    // MARK: - Budget History

    /// - Parameters:
    ///   - filter: the chip the screen opens on.
    ///   - monthAnchor: the month to select first - the card or allocation the user came from.
    ///   - contextName: the ledger's name, shown under the title so a group's history is never
    ///     mistaken for the personal one.
    static func makeBudgetHistoryViewController(
        ledgerScope: LedgerScope,
        filter: BudgetHistoryFilter,
        monthAnchor: Int?,
        contextName: String
    ) -> BudgetHistoryViewController {
        let viewModel = BudgetHistoryViewModel(
            ledgerScope: ledgerScope, filter: filter, monthAnchor: monthAnchor)
        return BudgetHistoryViewController(viewModel: viewModel, subtitle: contextName)
    }

    /// The budget history of one currency, for the Budgets tab. The main currency reads the main
    /// ledger; a wallet currency reads its wallets, and a row opens the wallet entry.
    static func makeEmbeddedBudgetHistoryViewController(
        currency: String, mainCurrency: String = AppConfig.currencyCode, monthAnchor: Int? = nil
    ) -> BudgetHistoryViewController {
        guard currency != mainCurrency else {
            let viewModel = BudgetHistoryViewModel(
                ledgerScope: .active, filter: .wholeMonth, monthAnchor: monthAnchor)
            return BudgetHistoryViewController(viewModel: viewModel, subtitle: "", embedded: true)
        }
        // `currency` may be a `BudgetKey` (the wallets in the main currency): read its plain code.
        let service = WalletBudgetHistoryService(currency: BudgetKey.currency(currency))
        let viewModel = BudgetHistoryViewModel(
            ledgerScope: .active, filter: .wholeMonth, monthAnchor: monthAnchor, service: service,
            currencyCode: WalletService.shared.planCurrency(currency))
        return BudgetHistoryViewController(
            viewModel: viewModel, subtitle: "", embedded: true,
            openTransaction: { transaction, from in
                guard let uuid = service.entryUuid(for: transaction) else { return }
                // A purchase on the wallet's card is a row of the main ledger.
                if let row = WalletService.shared.cards.row(entryUuid: uuid)?.transaction {
                    (from.parent as? BudgetsTabViewController)?.navigateToTransactionDetails(transaction: row)
                } else {
                    WalletNavigator.showEntry(uuid, from: from)
                }
            })
    }

    // MARK: - Projection Explainer

    /// Takes the projection rather than the inputs to build one: the card has already computed it, and
    /// a second construction site for that formula would drift from the first.
    static func makeProjectionExplainerViewController(
        projection: AllocationBalanceProjection,
        balanceDay: Int,
        allocations: [BudgetAllocation],
        monthAnchor: Int,
        ledgerScope: LedgerScope,
        breakdown: BalanceCommitments.Month?? = nil,
        currencyCode: String? = nil,
        walletHistories: (() -> [String: CategorySpendHistory])? = nil
    ) -> ProjectionExplainerViewController {
        return ProjectionExplainerViewController(
            contentView: ProjectionExplainerView(),
            viewModel: ProjectionExplainerViewModel(
                projection: projection,
                balanceDay: balanceDay,
                allocations: allocations,
                monthAnchor: monthAnchor,
                ledgerScope: ledgerScope,
                breakdown: breakdown,
                currencyCode: currencyCode,
                walletHistories: walletHistories))
    }

    // MARK: - Family groups (step 6b)

    func makeCreateGroupViewController(onCreated: ((FamilyGroup) -> Void)?) -> CreateGroupViewController {
        let viewController = CreateGroupViewController(viewModel: CreateGroupViewModel())
        viewController.onCreated = onCreated
        return viewController
    }

    /// Nil when no login is signed in.
    func makeGroupDetailsViewController(groupId: String) -> GroupDetailsViewController? {
        guard let account = ActiveSpace.shared.currentAccount else { return nil }
        let viewModel = GroupDetailsViewModel(groupId: groupId, account: account)
        return GroupDetailsViewController(viewModel: viewModel) { [unowned self] memberUid in
            // What this person sees. Google Drive groups keep the switches only, for now.
            if let store = GroupFamilyStore(groupId: groupId, account: account), store.mayLimit {
                let access = FamilyAccessViewController(store: store, personId: memberUid)
                access.makeRole = { [unowned self] uid in
                    self.makeMemberPermissionsViewController(groupId: groupId, memberUid: uid) ?? UIViewController()
                }
                return access
            }
            return self.makeMemberPermissionsViewController(groupId: groupId, memberUid: memberUid) ?? UIViewController()
        }
    }

    func makeMemberPermissionsViewController(groupId: String, memberUid: String) -> MemberPermissionsViewController? {
        guard let account = ActiveSpace.shared.currentAccount else { return nil }
        let viewModel = MemberPermissionsEditorViewModel(groupId: groupId, memberUid: memberUid, account: account)
        return MemberPermissionsViewController(viewModel: viewModel)
    }

    func makeGroupsListViewController() -> GroupsListViewController {
        GroupsListViewController(
            makeDetails: { [unowned self] groupId in
                self.makeGroupDetailsViewController(groupId: groupId) ?? UIViewController()
            },
            makeCreate: { [unowned self] in
                self.makeCreateGroupViewController { _ in
                    // Created and switched to: back to the Dashboard in the new group.
                    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                        .first?.rootViewController?.dismiss(animated: true)
                }
            })
    }

    func makeGroupJoinViewController(invite: GroupInvite, join: @escaping () throws -> Void) -> GroupJoinViewController {
        GroupJoinViewController(viewModel: GroupJoinViewModel(invite: invite, join: join))
    }
}
