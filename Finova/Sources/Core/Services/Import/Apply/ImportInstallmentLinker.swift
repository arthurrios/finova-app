//
//  ImportInstallmentLinker.swift
//  Finova
//
//  B6 option A (Arthur, 2026-12-09): a fatura line "Loja 3/10" is installment 3 of 10 of a real
//  series, on the card the fatura belongs to. Only a FATURA does this; an extrato or a CSV never
//  creates installments. Spec: side-session note `b6-installments-spec.md`; plan §6.1–6.5.
//
//  For each "n/m" row, in this order:
//  a. MATCH  — the series already has a child n (made by hand, or planned by an earlier import):
//              no new row. Its amount and placement are corrected, with a before-image for undo.
//  b. JOIN   — a series with total m and the same purchase exists, but has no child n: add only n.
//  c. CREATE — a new series: a hidden parent plus children 1…m. The past ones (1…n−1) go on
//              the past statements, so old bill totals change. Arthur's call, 2026-12-09 ("All, 1
//              to 10"): the card's history is complete from one import.
//
//  The match rule, exactly:
//    same card (both none, or the same card id)
//    AND installment number n and total m are equal (MATCH) / total m is equal (JOIN)
//    AND the titles are the same purchase: folded (lowercase, no accents, one space) with a trailing
//        " - Installment Parent" and a trailing n/m marker removed, then equal, or similarity ≥ 0.8
//    AND the amount is near: |existing − A| ≤ max(R$ 1,00, 5 % of A)
//    AND the position is near: the row's due month is within ±1 month of where child n belongs
//        (JOIN: where child k belongs, k − n months from it)
//    AND the parent is live, and this import has not already used that child.
//  Several candidates: the nearest position, then the lowest id.
//

import Foundation

final class ImportInstallmentLinker {

    /// The card a fatura belongs to, and the statement S its rows go on.
    struct CardLink {
        let card: CreditCard
        let statement: CreditCardStatement
    }

    /// What linking wrote, for the batch record and the reminders.
    struct Outcome {
        var inserted: [(localId: Int, uuid: String)] = []
        var matched = 0
        var joined = 0
        var created = 0
        var touchedStatements: Set<Int> = []
        var touchedMonths: Set<Int> = []

        mutating func merge(_ other: Outcome) {
            inserted += other.inserted
            matched += other.matched
            joined += other.joined
            created += other.created
            touchedStatements.formUnion(other.touchedStatements)
            touchedMonths.formUnion(other.touchedMonths)
        }
    }

    static let titleSimilarity = 0.8
    static let amountToleranceCents = 100
    static let amountTolerancePercent = 5

    private let db: DBHelper
    private let cardRepo: CreditCardRepository
    private let stmtRepo: StatementRepository
    private let cardService: CreditCardService
    private let batchRepo: ImportBatchRepository
    private let userId: String?
    private var calendar: Calendar { Calendar.current }

    init(
        db: DBHelper, batchRepo: ImportBatchRepository, userId: String?,
        transactionRepo: TransactionRepository
    ) {
        self.db = db
        self.cardRepo = CreditCardRepository(db: db)
        self.stmtRepo = StatementRepository(db: db)
        self.cardService = CreditCardService(
            cardRepo: cardRepo, stmtRepo: stmtRepo, transactionRepo: transactionRepo)
        self.batchRepo = batchRepo
        self.userId = userId
    }

    /// Rows one fatura row can write at most: a parent plus children n…m. Used for the batch cap.
    static func maxWrites(for rows: [ImportableRow]) -> Int {
        rows.reduce(0) { sum, row in
            guard let hint = row.installment else { return sum + 1 }
            return sum + hint.total + 1
        }
    }

    // MARK: - Card and statement (R2, R3)

    /// The user's live card with these last 4 digits. Several: the default one, else the lowest id.
    func card(last4: String?) -> CreditCard? {
        PDFImportEngine.matchCard(cardRepo.fetchAllCards(userId: userId ?? ""), last4: last4)
    }

    /// The card the review screen settled on: the user's pick, no card, or the printed last 4.
    func card(for context: ImportFaturaContext) -> CreditCard? {
        switch context.cardChoice {
        case .none: return nil
        case .automatic: return card(last4: context.accountLast4)
        case .card(let id):
            return cardRepo.fetchAllCards(userId: userId ?? "").first { $0.id == id && !$0.isDeleted }
        }
    }

    /// The fatura's due month: header due date, else period end, else the latest row date.
    static func dueDate(of context: ImportFaturaContext, rows: [ImportableRow]) -> Date? {
        context.dueDate ?? context.periodEnd
            ?? rows.map(\.model.data.dateTimestamp).max().map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    /// The first day of the month statement S closes in: due in the closing month when
    /// dueDay > closingDay, else in the month after it.
    static func closingMonthFirst(card: CreditCard, due: Date, calendar: Calendar = .current) -> Date? {
        guard let firstOfDue = calendar.date(from: calendar.dateComponents([.year, .month], from: due)) else { return nil }
        return card.dueDay > card.closingDay
            ? firstOfDue : (calendar.date(byAdding: .month, value: -1, to: firstOfDue) ?? firstOfDue)
    }

    /// Statement S as it is now, for the review screen. Never creates one.
    func existingStatement(card: CreditCard, due: Date) -> CreditCardStatement? {
        guard let closingFirst = Self.closingMonthFirst(card: card, due: due, calendar: calendar) else { return nil }
        return cardService.existingStatement(
            for: card, transactionDate: cardService.routingDate(forStatementMonthOf: closingFirst))
    }

    /// Statement S: the card's statement whose due date falls in the fatura's due month.
    func link(context: ImportFaturaContext, rows: [ImportableRow]) -> CardLink? {
        guard let card = card(for: context), card.id != nil,
              let due = Self.dueDate(of: context, rows: rows),
              let closingFirst = Self.closingMonthFirst(card: card, due: due, calendar: calendar) else { return nil }
        guard let statement = cardService.getOrCreateStatement(
            for: card, transactionDate: cardService.routingDate(forStatementMonthOf: closingFirst),
            userId: userId ?? card.userId), statement.id != nil else { return nil }
        return CardLink(card: card, statement: statement)
    }

    /// A row the user put on a card in the "Cartões" step: the statement its own date routes to,
    /// the same as a purchase added by hand. Made when it does not exist yet.
    func link(cardId: Int, purchaseDate: Date) -> CardLink? {
        guard let card = cardRepo.fetchAllCards(userId: userId ?? "").first(where: { $0.id == cardId && !$0.isDeleted }),
              let statement = cardService.getOrCreateStatement(
                for: card, transactionDate: purchaseDate, userId: userId ?? card.userId),
              statement.id != nil else { return nil }
        return CardLink(card: card, statement: statement)
    }

    /// Puts a one-off fatura row on the card and statement S. Its own date stays.
    static func onCard(_ model: TransactionModel, link: CardLink?) -> TransactionModel {
        guard let link, let cardId = link.card.id, let stmtId = link.statement.id else { return model }
        let d = model.data
        return TransactionModel(
            title: d.title, category: d.category, amount: d.amount, type: d.type,
            dateTimestamp: d.dateTimestamp, budgetMonthDate: d.budgetMonthDate,
            creditCardId: cardId, statementId: stmtId, isCreditCardStatement: false)
    }

    // MARK: - Series (R4)

    private struct Placement {
        let date: Int
        let budgetMonth: Int
        let statementId: Int?
    }

    private struct SeriesRow {
        let id: Int
        let uuid: String
        let title: String
        let amount: Int
        let date: Int
        let parentId: Int?
        let number: Int?
        let total: Int
        let cardId: Int?
        let hasInstallments: Bool
        let importBatchUuid: String?
        let type: String
    }

    /// Links every "n/m" row of one fatura. Each write is recorded as it happens (batch membership,
    /// match records), so a failure part way is undone by the ordinary rollback.
    func linkInstallments(
        _ rows: [ImportableRow], link: CardLink?, faturaDue: Date?,
        batchUuid: String, stampedAt: Int
    ) throws -> Outcome {
        var outcome = Outcome()
        guard !rows.isEmpty else { return outcome }
        var used: Set<Int> = []

        for row in rows {
            guard let hint = row.installment else { continue }
            let n = hint.index, m = hint.total
            let amount = row.model.data.amount
            let title = row.model.data.title
            let cardId = link?.card.id
            let placements = try placementsFrom(n: n, to: m, link: link, faturaDue: faturaDue)
            guard let placeN = placements[n] else { continue }
            let monthN = monthIndex(placeN.date)

            let series = seriesRows(total: m)
            let parents = Dictionary(uniqueKeysWithValues: series
                .filter { $0.hasInstallments && $0.parentId == nil }.map { ($0.id, $0) })
            let children = series.filter { $0.parentId != nil && $0.number != nil }

            func sameCard(_ r: SeriesRow) -> Bool { r.cardId == cardId }
            func parentOf(_ r: SeriesRow) -> SeriesRow? {
                guard let pid = r.parentId else { return nil }
                return parents[pid]
            }
            func samePurchase(_ r: SeriesRow) -> Bool {
                guard r.type == row.model.data.type else { return false }
                if let parent = parentOf(r) {
                    return Self.sameTitle(r.title, title) || Self.sameTitle(parent.title, title)
                }
                return Self.sameTitle(r.title, title)
            }

            // a. MATCH
            let matchCandidates = children.filter { c in
                c.number == n && !used.contains(c.id) && parentOf(c) != nil
                    && sameCard(c) && samePurchase(c) && Self.nearAmount(c.amount, amount)
                    && abs(monthIndex(c.date) - monthN) <= 1
            }
            if let hit = matchCandidates.min(by: { a, b in
                (abs(monthIndex(a.date) - monthN), a.id) < (abs(monthIndex(b.date) - monthN), b.id)
            }), let before = db.importTouchedRow(id: hit.id) {
                used.insert(hit.id)
                let changed = before.amount != amount || before.date != placeN.date
                    || before.budgetMonthDate != placeN.budgetMonth
                    || before.statementId != placeN.statementId || before.creditCardId != cardId
                if changed {
                    db.updateImportMatchedRow(
                        id: hit.id, amount: amount, date: placeN.date, budgetMonthDate: placeN.budgetMonth,
                        creditCardId: cardId, statementId: placeN.statementId, stamp: stampedAt)
                }
                let owner = hit.importBatchUuid ?? parentOf(hit)?.importBatchUuid
                db.recordImportMatch(
                    batchUuid: batchUuid, transactionUuid: hit.uuid, kind: .matched,
                    before: ImportMatchBefore(
                        amount: before.amount, date: before.date, budgetMonthDate: before.budgetMonthDate,
                        creditCardId: before.creditCardId, statementId: before.statementId),
                    ownerBatchUuid: owner == batchUuid ? nil : owner,
                    matchedAt: changed ? stampedAt : (before.updatedAt ?? stampedAt))
                // The file's own line is now "imported": a second import of it is a duplicate.
                try? batchRepo.recordRows([ImportBatchRow(
                    batchUuid: batchUuid, transactionUuid: "matched:\(hit.uuid)",
                    sourceLine: row.sourceLine, rowFingerprint: row.fingerprint)])
                outcome.matched += 1
                for id in [before.statementId, placeN.statementId].compactMap({ $0 }) {
                    outcome.touchedStatements.insert(id)
                }
                outcome.touchedMonths.insert(Date(timeIntervalSince1970: TimeInterval(before.date)).monthAnchor)
                outcome.touchedMonths.insert(placeN.budgetMonth)
                continue
            }

            // b. JOIN: a series with total m, the same purchase, a consistent sibling, and no child n.
            let joinParent = parents.values.filter { parent in
                guard sameCard(parent) || children.contains(where: { $0.parentId == parent.id && sameCard($0) })
                else { return false }
                let kids = children.filter { $0.parentId == parent.id }
                guard !kids.contains(where: { $0.number == n }) else { return false }
                guard Self.sameTitle(parent.title, title) || kids.contains(where: { Self.sameTitle($0.title, title) })
                else { return false }
                return kids.contains { kid in
                    guard let k = kid.number, sameCard(kid), Self.nearAmount(kid.amount, amount) else { return false }
                    return abs(monthIndex(kid.date) - (monthN + (k - n))) <= 1
                }
            }.min(by: { $0.id < $1.id })

            if let parent = joinParent {
                let child = childModel(
                    title: title, category: row.model.data.category, type: row.model.data.type,
                    amount: amount, parentId: parent.id, number: n, total: m, original: amount * m,
                    cardId: cardId, placement: placeN)
                let inserted = try insert([child], batchUuid: batchUuid, stampedAt: stampedAt,
                                          fingerprints: [row.fingerprint], lines: [row.sourceLine])
                outcome.inserted += inserted
                db.recordImportMatch(
                    batchUuid: batchUuid, transactionUuid: parent.uuid, kind: .joined, before: nil,
                    ownerBatchUuid: parent.importBatchUuid == batchUuid ? nil : parent.importBatchUuid,
                    matchedAt: stampedAt)
                outcome.joined += 1
                if let id = placeN.statementId { outcome.touchedStatements.insert(id) }
                outcome.touchedMonths.insert(placeN.budgetMonth)
                continue
            }

            // c. CREATE: a hidden parent plus children 1…m.
            let parentDate = virtualStart(n: n, placementN: placeN, link: link)
            let parentModel = TransactionModel(
                title: "\(title) - Installment Parent", category: row.model.data.category,
                amount: 0, type: row.model.data.type,
                dateTimestamp: Int(parentDate.timeIntervalSince1970),
                budgetMonthDate: parentDate.monthAnchor,
                hasInstallments: true, originalAmount: amount * m, totalInstallments: m,
                creditCardId: cardId)
            let parentRow = try insert([parentModel], batchUuid: batchUuid, stampedAt: stampedAt,
                                       fingerprints: ["\(row.fingerprint)#series"], lines: [row.sourceLine])
            guard let parentId = parentRow.first?.localId else { continue }
            outcome.inserted += parentRow

            let past = try placementsBefore(n: n, start: parentDate, placementN: placeN, link: link)
            var kids: [TransactionModel] = []
            var prints: [String] = []
            for k in 1...m {
                guard let place = k < n ? past[k] : placements[k] else { continue }
                kids.append(childModel(
                    title: title, category: row.model.data.category, type: row.model.data.type,
                    amount: amount, parentId: parentId, number: k, total: m, original: amount * m,
                    cardId: cardId, placement: place))
                // Child n carries the file line's own fingerprint; the others are derived.
                prints.append(k == n ? row.fingerprint : "\(row.fingerprint)#\(k)")
                if let id = place.statementId { outcome.touchedStatements.insert(id) }
                outcome.touchedMonths.insert(place.budgetMonth)
            }
            let insertedKids = try insert(kids, batchUuid: batchUuid, stampedAt: stampedAt,
                                          fingerprints: prints, lines: kids.map { _ in row.sourceLine })
            outcome.inserted += insertedKids
            for kid in insertedKids { used.insert(kid.localId) }
            outcome.created += 1
        }
        return outcome
    }

    // MARK: - Helpers

    /// Where child k goes, for k in n…m. With a card: S, then the next statements in the chain.
    private func placementsFrom(n: Int, to m: Int, link: CardLink?, faturaDue: Date?) throws -> [Int: Placement] {
        guard n >= 1, m >= n else { return [:] }
        var out: [Int: Placement] = [:]
        if let link, link.card.id != nil {
            var statement: CreditCardStatement? = link.statement
            for k in n...m {
                guard let current = statement, let id = current.id else { break }
                out[k] = Placement(
                    date: Int(current.dueDate.timeIntervalSince1970),
                    budgetMonth: current.dueDate.monthAnchor, statementId: id)
                if k < m {
                    statement = cardService.nextStatement(
                        after: current, for: link.card, userId: userId ?? link.card.userId)
                }
            }
        } else if let due = faturaDue {
            for k in n...m {
                let date = calendar.date(byAdding: .month, value: k - n, to: due) ?? due
                out[k] = Placement(
                    date: Int(date.timeIntervalSince1970), budgetMonth: date.monthAnchor, statementId: nil)
            }
        }
        return out
    }

    /// Where the past children 1…n−1 go. With a card: the statement the purchase date routes to,
    /// start + (k − 1) months, made when it does not exist yet. The same rule the repair pass uses,
    /// so a later pass leaves them where they are. With no card: child n's month, k − n months away.
    private func placementsBefore(n: Int, start: Date, placementN: Placement, link: CardLink?) throws -> [Int: Placement] {
        guard n > 1 else { return [:] }
        var out: [Int: Placement] = [:]
        for k in 1..<n {
            if let link, link.card.id != nil {
                let routed = calendar.date(byAdding: .month, value: k - 1, to: start) ?? start
                guard let statement = cardService.getOrCreateStatement(
                    for: link.card, transactionDate: routed, userId: userId ?? link.card.userId),
                    let id = statement.id else { continue }
                out[k] = Placement(
                    date: Int(statement.dueDate.timeIntervalSince1970),
                    budgetMonth: statement.dueDate.monthAnchor, statementId: id)
            } else {
                let placed = Date(timeIntervalSince1970: TimeInterval(placementN.date))
                let date = calendar.date(byAdding: .month, value: k - n, to: placed) ?? placed
                out[k] = Placement(date: Int(date.timeIntervalSince1970), budgetMonth: date.monthAnchor, statementId: nil)
            }
        }
        return out
    }

    /// The parent's date: a purchase date that the existing repair pass
    /// (`repairInstallmentStatementLinks`, start + (k − 1) months) routes child n back to S from.
    private func virtualStart(n: Int, placementN: Placement, link: CardLink?) -> Date {
        let placed = Date(timeIntervalSince1970: TimeInterval(placementN.date))
        guard let link else {
            return calendar.date(byAdding: .month, value: -(n - 1), to: placed) ?? placed
        }
        // A day in S's closing month that routes to S: the 1st (before any closing day > 1), or
        // the 2nd of the month before for a card closing on the 1st. Both survive month arithmetic.
        let closing = calendar.dateComponents([.year, .month], from: link.statement.closingDate)
        let firstOfClosing = calendar.date(from: closing) ?? link.statement.closingDate
        let routed = link.card.closingDay > 1
            ? firstOfClosing
            : (calendar.date(byAdding: DateComponents(month: -1, day: 1), to: firstOfClosing) ?? firstOfClosing)
        return calendar.date(byAdding: .month, value: -(n - 1), to: routed) ?? routed
    }

    private func childModel(
        title: String, category: String, type: String, amount: Int, parentId: Int,
        number: Int, total: Int, original: Int, cardId: Int?, placement: Placement
    ) -> TransactionModel {
        TransactionModel(
            title: title, category: category, amount: amount, type: type,
            dateTimestamp: placement.date, budgetMonthDate: placement.budgetMonth,
            parentTransactionId: parentId, originalAmount: original,
            installmentNumber: number, totalInstallments: total,
            creditCardId: cardId, statementId: placement.statementId,
            isCreditCardStatement: cardId != nil ? false : nil,
            unadjustedDateTimestamp: placement.date, seriesPeriod: placement.budgetMonth)
    }

    private func insert(
        _ models: [TransactionModel], batchUuid: String, stampedAt: Int,
        fingerprints: [String], lines: [Int?]
    ) throws -> [(localId: Int, uuid: String)] {
        guard !models.isEmpty else { return [] }
        let uuids = models.map { _ in UUID().uuidString }
        var result: [(localId: Int, uuid: String)] = []
        try db.inTransaction {
            result = try db.insertTransactionsBatch(
                models, uuids: uuids, importBatchUuid: batchUuid, stampedAt: stampedAt)
        }
        TransactionRepository.invalidateCache()
        try? batchRepo.recordRows(zip(result, zip(fingerprints, lines)).map { ins, meta in
            ImportBatchRow(batchUuid: batchUuid, transactionUuid: ins.uuid,
                           sourceLine: meta.1, rowFingerprint: meta.0)
        })
        return result
    }

    private func seriesRows(total: Int) -> [SeriesRow] {
        let scope = userId == nil ? "" : "AND (user_id = ? OR user_id IS NULL)"
        var bindings: [Any?] = [total]
        if let userId { bindings.append(userId) }
        return db.queryRows("""
            SELECT id, uuid, title, amount, date, parent_transaction_id, installment_number,
                   total_installments, credit_card_id, has_installments, import_batch_uuid, type
              FROM Transactions
             WHERE (is_deleted IS NULL OR is_deleted = 0) AND total_installments = ? \(scope);
            """, bindings).compactMap { r in
            guard let id = r["id"] as? Int, let uuid = r["uuid"] as? String else { return nil }
            let parentId = r["parent_transaction_id"] as? Int
            return SeriesRow(
                id: id, uuid: uuid, title: r["title"] as? String ?? "", amount: r["amount"] as? Int ?? 0,
                date: r["date"] as? Int ?? 0,
                // A self-referencing parent marks a recurring row, never an installment child.
                parentId: parentId == id ? nil : parentId,
                number: r["installment_number"] as? Int, total: total,
                cardId: r["credit_card_id"] as? Int,
                hasInstallments: (r["has_installments"] as? Int ?? 0) == 1,
                importBatchUuid: r["import_batch_uuid"] as? String,
                type: r["type"] as? String ?? "")
        }
    }

    private func monthIndex(_ timestamp: Int) -> Int {
        let c = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
        return (c.year ?? 0) * 12 + (c.month ?? 0)
    }

    // MARK: - Match rule pieces (static, so tests can pin them)

    static func nearAmount(_ existing: Int, _ imported: Int) -> Bool {
        abs(existing - imported) <= max(amountToleranceCents, abs(imported) * amountTolerancePercent / 100)
    }

    /// Folded title with " - Installment Parent" and a trailing n/m marker removed.
    static func purchaseKey(_ title: String) -> String {
        var t = title.normalizedForSearch()
        if t.hasSuffix(" - installment parent") { t.removeLast(" - installment parent".count) }
        if let re = try? NSRegularExpression(
            pattern: #"[\s\-–—·:|]*(?:(?:parcela|parcelas|parc\.?)\s*)?\d{1,2}\s*/\s*\d{1,2}\s*$"#),
           let hit = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let range = Range(hit.range, in: t) {
            t.removeSubrange(range)
        }
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—·:|"))
    }

    static func sameTitle(_ a: String, _ b: String) -> Bool {
        let ka = purchaseKey(a), kb = purchaseKey(b)
        guard !ka.isEmpty, !kb.isEmpty else { return false }
        return ka == kb || TitleSimilarity.score(ka, kb) >= titleSimilarity
    }
}

// MARK: - Reminders (R6)

/// Rebuilds the month-bucketed installment reminders for the given months from ALL live installment
/// children in each month. A month with none left loses its reminder pair, by month key.
enum ImportInstallmentReminders {
    static func rebuild(months: Set<Int>, db: DBHelper) {
        guard !months.isEmpty else { return }
        let calendar = Calendar.current
        for anchor in months {
            let start = Date(timeIntervalSince1970: TimeInterval(anchor))
            guard let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            let rows = db.queryRows("""
                SELECT id, title, amount, date, budget_month_date, category, type,
                       parent_transaction_id, installment_number, total_installments
                  FROM Transactions
                 WHERE (is_deleted IS NULL OR is_deleted = 0)
                   AND installment_number IS NOT NULL AND parent_transaction_id IS NOT NULL
                   AND date >= ? AND date < ?;
                """, [Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970)])
            let models = rows.map { r in
                TransactionModel(
                    id: r["id"] as? Int, title: r["title"] as? String ?? "",
                    category: r["category"] as? String ?? "", amount: r["amount"] as? Int ?? 0,
                    type: r["type"] as? String ?? "", dateTimestamp: r["date"] as? Int ?? 0,
                    budgetMonthDate: r["budget_month_date"] as? Int ?? anchor,
                    parentTransactionId: r["parent_transaction_id"] as? Int,
                    installmentNumber: r["installment_number"] as? Int,
                    totalInstallments: r["total_installments"] as? Int)
            }
            let key = "\(calendar.component(.year, from: start))-\(calendar.component(.month, from: start))"
            InstallmentNotificationManager.shared.cancelNotification(forMonthKey: key)
            if !models.isEmpty {
                InstallmentNotificationManager.shared.scheduleNotifications(for: models)
            }
        }
    }
}
