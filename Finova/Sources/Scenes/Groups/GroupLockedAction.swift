//
//  GroupLockedAction.swift
//  Finova
//
//  Layer 1 on screen (docs/family-groups-plan.md 9.3 A, Arthur's pick): an action a member may not
//  do in the active group stays visible with a lock, and a tap says who did not give access:
//  "Ana did not give you access to delete transactions." In the personal space nothing changes.
//

import UIKit

enum GroupLockedAction {

    static let lockSymbol = "lock.fill"

    // MARK: - Decisions

    /// The decision for an action in the active space.
    static func decision(_ action: GroupAction) -> GroupDecision {
        GroupWriteGate.decide(action)
    }

    /// The decision for editing or deleting one row (by the row's own space).
    static func decision(_ table: GroupDataTable, id: Int?, delete: Bool) -> GroupDecision {
        guard let id else { return .allowed }
        return GroupWriteGate.decideRow(table, id: id, delete: delete)
    }

    /// True when allowed. Otherwise shows the "no access" alert on `presenter` and returns false.
    @discardableResult
    static func ensure(_ action: GroupAction, from presenter: UIViewController?) -> Bool {
        ensure(decision(action), action: action, from: presenter)
    }

    /// Same, for one row.
    @discardableResult
    static func ensure(_ table: GroupDataTable, id: Int?, delete: Bool, from presenter: UIViewController?) -> Bool {
        guard let id else { return true }
        let createdBy = GroupWriteGate.isGroupRow(table, id: id)
            ? DBHelper.shared.queryRows("SELECT created_by_uid FROM \(table.rawValue) WHERE id = ?;", [id])
                .first?["created_by_uid"] as? String
            : nil
        let action: GroupAction = delete ? .delete(table.kind, createdBy: createdBy) : .edit(table.kind, createdBy: createdBy)
        return ensure(decision(table, id: id, delete: delete), action: action, from: presenter)
    }

    @discardableResult
    static func ensure(_ decision: GroupDecision, action: GroupAction, from presenter: UIViewController?) -> Bool {
        guard case .denied(let denial) = decision else { return true }
        showDenied(denial, action: action, from: presenter)
        return false
    }

    /// Shows the alert for a write the data layer refused.
    static func showDenied(_ error: GroupWriteDenied, from presenter: UIViewController?) {
        showDenied(error.denial, action: error.action, from: presenter)
    }

    // MARK: - Lock on a control

    /// Adds or removes the lock on a button. The button stays enabled: the tap explains.
    static func applyLock(to button: UIButton, locked: Bool) {
        if locked {
            let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            let color = button.currentTitleColor
            if let symbol = UIImage(systemName: lockSymbol, withConfiguration: config)?
                .withTintColor(color, renderingMode: .alwaysOriginal) {
                // The lock takes the label's color and keeps a small gap before the text.
                let gap: CGFloat = 6
                let size = CGSize(width: symbol.size.width + gap, height: symbol.size.height)
                let padded = UIGraphicsImageRenderer(size: size).image { _ in
                    symbol.draw(at: .zero)
                }.withRenderingMode(.alwaysOriginal)
                button.setImage(padded, for: .normal)
            }
            button.accessibilityHint = "groups.denied.title".localized
        } else if button.accessibilityHint == "groups.denied.title".localized {
            button.setImage(nil, for: .normal)
            button.accessibilityHint = nil
        }
    }

    private static let badgeTag = 0x6C6F636B  // "lock"

    /// A small lock in the top-right corner of an icon-only control (the + buttons). Removed again
    /// when `locked` is false. The control stays enabled: the tap explains.
    static func setLockBadge(on view: UIView, locked: Bool, inset: CGFloat = Metrics.spacing1) {
        let existing = view.viewWithTag(badgeTag)
        guard locked else { existing?.removeFromSuperview(); return }
        guard existing == nil else { return }
        let config = UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        let badge = UIImageView(image: UIImage(systemName: lockSymbol, withConfiguration: config))
        badge.tag = badgeTag
        badge.tintColor = Colors.gray500
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: view.topAnchor, constant: inset),
            badge.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
        ])
    }

    /// The image of a swipe action or menu item: the lock when denied, else `image`.
    static func image(_ image: UIImage?, locked: Bool) -> UIImage? {
        locked ? UIImage(systemName: lockSymbol) : image
    }

    // MARK: - Text

    /// "<owner> did not give you access to <action>." and the other refusals.
    static func message(for denial: GroupDenial, action: GroupAction, group: FamilyGroup?) -> String {
        let owner = group.flatMap { g in g.members.first { $0.uid == g.ownerUid }?.name } ?? ""
        let ownerName = owner.isEmpty ? "groups.denied.theOwner".localized : owner
        switch denial {
        case .noPermission:
            return String(format: "groups.denied.noPermission".localized, ownerName, phrase(for: action))
        case .notHydrated:
            return "groups.denied.notHydrated".localized
        case .onlyOwner, .ownerCanNotLeave, .cannotRemoveOwner:
            return String(format: "groups.denied.onlyOwner".localized, ownerName)
        case .notAMember:
            return "groups.denied.notAMember".localized
        }
    }

    static func phrase(for action: GroupAction) -> String {
        func kindKey(_ kind: GroupDataKind) -> String {
            switch kind {
            case .transactions: return "transactions"
            case .budgets: return "budgets"
            case .cards: return "cards"
            }
        }
        switch action {
        case .create(let kind): return "groups.action.create.\(kindKey(kind))".localized
        case .edit(let kind, _): return "groups.action.edit.\(kindKey(kind))".localized
        case .delete(let kind, _), .automaticPass(let kind): return "groups.action.delete.\(kindKey(kind))".localized
        default: return "groups.action.generic".localized
        }
    }

    private static func showDenied(_ denial: GroupDenial, action: GroupAction, from presenter: UIViewController?) {
        let text = message(for: denial, action: action, group: ActiveSpace.shared.currentGroup)
        let alert = UIAlertController(title: "groups.denied.title".localized, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        let present: () -> Void = { (presenter ?? UIApplication.topViewController())?.present(alert, animated: true) }
        if Thread.isMainThread { present() } else { DispatchQueue.main.async(execute: present) }
    }
}

private extension UIApplication {
    static func topViewController() -> UIViewController? {
        let window = shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// A refused group write reads as the same sentence the lock shows, wherever an error alert shows it.
extension GroupWriteDenied: LocalizedError {
    var errorDescription: String? {
        GroupLockedAction.message(for: denial, action: action,
                                  group: GroupSpaceStore.load(groupId: groupId, db: ActiveSpace.shared.database))
    }
}
