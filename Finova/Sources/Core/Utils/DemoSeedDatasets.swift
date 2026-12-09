//
//  DemoSeedDatasets.swift
//  Finova
//
//  The content `DemoSeedGenerator` writes: a Brazilian ledger (Portuguese, reais — the default) and
//  an American one (English, dollars), each written for its own country — local merchants, prices
//  and habits — rather than one ledger with the numbers converted.
//

#if DEBUG || DEMO
import Foundation

struct DemoDataset {

    // MARK: - Shape

    struct Card {
        enum Role {
            /// Closes about a week from today: its current statement is open.
            case open
            /// Closed a few days ago and falls due in a few days: its current statement is closed.
            case closed
        }
        let name: String
        let lastFour: String
        let brand: CardBrand
        let color: CardColor
        let limit: Double
        let role: Role
    }

    /// When an item happens. Month offsets are relative to the current month (0), history runs
    /// from -11, and anything at or after today only appears where the schedule is meant to be planned.
    enum Schedule {
        /// A monthly series starting at the first history month, generated through the app's horizon.
        case recurring(day: Int, card: Int?)
        /// A one-off on each of `days`, in every history month (or only `months`). Amounts vary.
        case monthly(days: [Int], months: Set<Int>?, card: Int?)
        /// An installment purchase made in month `monthOffset`.
        case installments(count: Int, monthOffset: Int, day: Int, card: Int?)
        /// A one-off in whichever seeded month (history or the next five) is this calendar month.
        case yearly(month: Int, day: Int, card: Int?)
        /// A one-off dated today, never on a card: a card's budget month can be the next one. Fills the
        /// open month on any date, so budget history's "so far" figures have something to show.
        case today
    }

    struct Item {
        let title: String
        let category: TransactionCategory
        let type: TransactionType
        /// Major units (reais, dollars, yen). For installments, the purchase total.
        let amount: Double
        let schedule: Schedule
    }

    /// A spending tag and the categories it groups, written in the dataset's own language.
    struct Tag {
        let name: String
        let categories: [TransactionCategory]
        /// A Lucide asset from the 2.0 icon set (nil = the tag's default glyph).
        var icon: String? = nil
    }

    /// A user-made category beyond `pets` (seed v10), with a Lucide icon from the 2.0 set. Fixed
    /// key, so the static items below can point at it before the seed creates it.
    struct CustomCategory {
        let category: TransactionCategory
        let name: String
        let icon: String
        let colorIndex: Int
    }

    let currency: String
    let cards: [Card]
    let items: [Item]
    /// An installment purchase whose last two installments get paid ahead of time.
    let earlyPaidTitle: String?
    /// An installment purchase that gets cancelled (estorno) after the first installments.
    let cancelledTitle: String?
    /// The refund row's title, `%@` = the purchase. Fixed per dataset: the app's own string follows
    /// the phone's language at seed time, which put English in the Portuguese ledger.
    let refundTitleFormat: String
    /// The one user-made category the screenshots show (custom categories, 2.0), in the dataset's
    /// own language. Its rows point at `DemoDataset.pets`.
    let petsName: String
    let petsLanguage: String
    let tags: [Tag]
    /// Seed v10: more user-made categories with icons from the grouped Lucide picker.
    let customCategories: [CustomCategory]

    /// Fixed key, so a static dataset can point at a category the seed creates at run time.
    static let pets = TransactionCategory(key: "custom_demo_pets")
    static let coffee = TransactionCategory(key: "custom_demo_coffee")
    static let plants = TransactionCategory(key: "custom_demo_plants")

    // MARK: - Lookup

    /// BRL gets the Brazilian ledger; every other currency gets the American one. Its amounts are
    /// always stored as dollars-and-cents, so in a zero-decimal currency (yen) they read about a
    /// hundred times larger — roughly the right magnitude, and far better than seven-yen coffees.
    static func forCurrency(_ code: String) -> DemoDataset {
        code == "BRL" ? brazil : unitedStates
    }

    // MARK: - Builders

    private static func rec(_ title: String, _ category: TransactionCategory, _ amount: Double,
                            day: Int, card: Int? = nil, income: Bool = false) -> Item {
        Item(title: title, category: category, type: income ? .income : .expense, amount: amount,
             schedule: .recurring(day: day, card: card))
    }

    private static func monthly(_ title: String, _ category: TransactionCategory, _ amount: Double,
                                days: [Int], months: Set<Int>? = nil, card: Int? = nil,
                                income: Bool = false) -> Item {
        Item(title: title, category: category, type: income ? .income : .expense, amount: amount,
             schedule: .monthly(days: days, months: months, card: card))
    }

    private static func inst(_ title: String, _ category: TransactionCategory, total: Double,
                             _ count: Int, month: Int, day: Int, card: Int? = nil) -> Item {
        Item(title: title, category: category, type: .expense, amount: total,
             schedule: .installments(count: count, monthOffset: month, day: day, card: card))
    }

    private static func yearly(_ title: String, _ category: TransactionCategory, _ amount: Double,
                               month: Int, day: Int, card: Int? = nil, income: Bool = false) -> Item {
        Item(title: title, category: category, type: income ? .income : .expense, amount: amount,
             schedule: .yearly(month: month, day: day, card: card))
    }

    private static func today(_ title: String, _ category: TransactionCategory, _ amount: Double) -> Item {
        Item(title: title, category: category, type: .expense, amount: amount, schedule: .today)
    }

    // MARK: - Brazil (BRL, default)

    static let brazil = DemoDataset(
        currency: "BRL",
        cards: [
            Card(name: "Banco Aurora Platinum", lastFour: "4321", brand: .mastercard, color: .purple,
                 limit: 12_000, role: .open),
            Card(name: "Banco Horizonte Black", lastFour: "8765", brand: .visa, color: .black,
                 limit: 25_000, role: .closed),
        ],
        items: [
            // Fixed monthly
            rec("Salário – Acme Tecnologia", .salary, 14_500, day: 5, income: true),
            rec("Aluguel", .homeMaintenance, 2_800, day: 10),
            rec("Condomínio Ed. Jardins", .bankSlip, 780, day: 10),
            rec("Internet + celular", .communication, 189.90, day: 15),
            rec("Streaming de filmes", .subscriptions, 44.90, day: 12, card: 0),
            rec("Streaming de música", .subscriptions, 34.90, day: 18, card: 0),
            rec("Academia", .fitness, 129.90, day: 3, card: 1),
            rec("Seguro do carro", .insurance, 212.40, day: 20),
            rec("Plano de saúde", .healthcare, 689, day: 8),
            rec("Curso de inglês", .education, 390, day: 7),
            rec("Investimento – Renda fixa", .investments, 1_000, day: 6),
            rec("Reserva de emergência", .savings, 500, day: 6),
            rec("Doação – ONG do bairro", .donations, 50, day: 25, card: 1),

            // Installments
            inst("Financiamento do carro", .loans, total: 55_200, 48, month: -20, day: 15),
            inst("IPTU", .taxes, total: 1_840, 10, month: -7, day: 12),
            inst("Celular novo", .miscellaneous, total: 9_599, 12, month: -4, day: 18, card: 1),
            inst("Geladeira nova", .homeMaintenance, total: 4_299, 10, month: -2, day: 9, card: 0),
            inst("Passagens – Florianópolis", .travel, total: 1_380, 6, month: -3, day: 14, card: 1),
            inst("Tênis de corrida", .clothing, total: 699.90, 3, month: -1, day: 20, card: 0),
            inst("Curso online – Plano anual", .education, total: 1_188, 12, month: -5, day: 2, card: 0),
            inst("Fone de ouvido", .entertainment, total: 449.90, 5, month: -2, day: 22, card: 1),

            // Day to day
            monthly("Supermercado", .market, 620, days: [7]),
            monthly("Ração e petiscos – Thor", pets, 189.90, days: [8], card: 0),
            monthly("Cafeteria Grão Dourado", coffee, 16.50, days: [3, 10, 17, 24], card: 0),
            monthly("Floricultura Ipê", plants, 72, days: [15], months: [-5, -3, -1, 0]),
            monthly("Atacado do bairro", .groceries, 480, days: [21]),
            monthly("Feira livre", .groceries, 95, days: [14, 28]),
            monthly("Delivery de comida", .meals, 68, days: [9, 24], card: 0),
            monthly("Restaurante", .meals, 210, days: [16], months: [-5, -3, -1, 0], card: 1),
            monthly("Corrida de app", .transportation, 32, days: [4, 13, 27], card: 0),
            monthly("Posto de gasolina", .transportation, 260, days: [11], card: 1),
            monthly("Conta de luz", .utilities, 245, days: [17]),
            monthly("Conta de água", .utilities, 98, days: [19]),
            monthly("Farmácia", .healthcare, 86, days: [13], months: [-5, -3, -2, 0]),
            monthly("Loja de roupas", .clothing, 289, days: [12], months: [-4, -1], card: 0),
            monthly("Cinema", .entertainment, 92, days: [22], months: [-5, -3, -1, 0], card: 0),
            monthly("Barbearia", .personalCare, 70, days: [20]),
            monthly("Lavanderia", .miscellaneous, 45, days: [26]),
            monthly("Pix recebido – Mariana", .transfer, 150, days: [25], months: [-4, -2, 0], income: true),
            monthly("Pix enviado – Racha do churrasco", .transfer, 85, days: [8], months: [-3]),
            monthly("Freela UX – Studio Norte", .salary, 1_800, days: [18], months: [-4, -1], income: true),
            monthly("Presente – Aniversário da mãe", .gifts, 180, days: [2], months: [-2]),
            monthly("Pousada em Floripa", .travel, 1_140, days: [24], months: [-3]),

            // This month so far: two categories past their plan, two with room left
            today("Jantar de aniversário", .meals, 420),
            today("Ingressos – Show", .entertainment, 380),
            today("Atacado – Compra do mês", .groceries, 310),
            today("Posto – Tanque cheio", .transportation, 180),

            // Once a year
            yearly("13º salário – 1ª parcela", .salary, 7_250, month: 11, day: 28, income: true),
            yearly("13º salário – 2ª parcela", .salary, 6_100, month: 12, day: 18, income: true),
            yearly("Presentes de Natal", .gifts, 1_200, month: 12, day: 20, card: 0),
            yearly("Veterinário – vacinas", pets, 420, month: 3, day: 14, card: 1),
            yearly("Black Friday – Eletrônicos", .miscellaneous, 850, month: 11, day: 27, card: 0),
            yearly("IPVA", .taxes, 2_480, month: 1, day: 15),
            yearly("Restituição do IR", .taxes, 1_380, month: 6, day: 30, income: true),
        ],
        earlyPaidTitle: "Geladeira nova",
        cancelledTitle: "Fone de ouvido",
        refundTitleFormat: "Estorno — %@",
        petsName: "Pet",
        petsLanguage: "pt-BR",
        tags: [
            Tag(name: "Essenciais", categories: [
                .homeMaintenance, .bankSlip, .utilities, .market, .groceries, .healthcare,
                .transportation, .insurance, .communication, .taxes, .loans,
            ], icon: "lucide_iconHome"),
            Tag(name: "Lazer", categories: [
                .meals, .entertainment, .clothing, .travel, .personalCare, .gifts, .fitness,
                .subscriptions, coffee, plants,
            ], icon: "lucide_iconParty"),
        ],
        customCategories: [
            CustomCategory(category: coffee, name: "Café", icon: "lucide_iconCoffee", colorIndex: 1),
            CustomCategory(category: plants, name: "Plantas", icon: "lucide_iconPlant", colorIndex: 4),
        ]
    )

    // MARK: - United States (USD)

    static let unitedStates = DemoDataset(
        currency: "USD",
        cards: [
            Card(name: "Summit Bank Preferred", lastFour: "4417", brand: .visa, color: .blue,
                 limit: 15_000, role: .open),
            Card(name: "Northwind Gold", lastFour: "1009", brand: .mastercard, color: .gold,
                 limit: 20_000, role: .closed),
        ],
        items: [
            rec("Paycheck – Acme Corp", .salary, 3_400, day: 1, income: true),
            rec("Paycheck – Acme Corp (mid-month)", .salary, 3_400, day: 15, income: true),
            rec("Rent – Maple Court Apts", .homeMaintenance, 2_450, day: 1),
            rec("Phone + internet", .communication, 85, day: 15),
            rec("Movie streaming", .subscriptions, 15.49, day: 12, card: 0),
            rec("Music streaming", .subscriptions, 11.99, day: 18, card: 0),
            rec("Gym membership", .fitness, 24.99, day: 3, card: 1),
            rec("Auto insurance", .insurance, 146.20, day: 20),
            rec("Online courses", .education, 59, day: 7, card: 0),
            rec("Roth IRA", .investments, 500, day: 3),
            rec("Savings transfer", .savings, 400, day: 2),
            rec("Donation – Food bank", .donations, 25, day: 25, card: 1),

            inst("Auto loan", .loans, total: 29_340, 60, month: -20, day: 15),
            inst("New phone", .miscellaneous, total: 1_199, 12, month: -4, day: 18, card: 1),
            inst("New refrigerator", .homeMaintenance, total: 1_899, 10, month: -2, day: 9, card: 0),
            inst("Flights – NYC ⇄ Miami", .travel, total: 684, 3, month: -3, day: 14, card: 1),
            inst("Running shoes", .clothing, total: 240, 4, month: -1, day: 20, card: 0),
            inst("Online class – Annual", .education, total: 180, 12, month: -5, day: 2, card: 0),
            inst("Headphones", .entertainment, total: 349, 5, month: -2, day: 22, card: 1),

            monthly("Grocery store", .groceries, 142, days: [6, 20]),
            monthly("Corner market", .market, 88, days: [13]),
            monthly("Pet food – Biscuit", pets, 64.99, days: [8], card: 0),
            monthly("Warehouse club", .market, 210, days: [27]),
            monthly("Coffee shop", coffee, 6.75, days: [3, 10, 17], card: 0),
            monthly("Garden center", plants, 38, days: [15], months: [-5, -3, -1, 0]),
            monthly("Lunch out", .meals, 14.50, days: [8, 22], card: 0),
            monthly("Food delivery", .meals, 38, days: [15], card: 1),
            monthly("Rideshare", .transportation, 24, days: [5, 19], card: 0),
            monthly("Gas station", .transportation, 52, days: [9, 23], card: 1),
            monthly("Electric bill", .utilities, 128, days: [17]),
            monthly("Pharmacy", .healthcare, 34, days: [13], months: [-5, -3, -2, 0]),
            monthly("Clothing store", .clothing, 128, days: [12], months: [-4, -1], card: 0),
            monthly("Movie theater", .entertainment, 34, days: [22], months: [-5, -3, -1, 0], card: 0),
            monthly("Haircut", .personalCare, 26, days: [20]),
            monthly("Household supplies", .miscellaneous, 76, days: [11], card: 1),
            monthly("Online order", .miscellaneous, 64, days: [4], card: 0),
            monthly("Hardware store", .homeMaintenance, 96, days: [16], months: [-5, -2]),
            monthly("Payment from Alex", .transfer, 60, days: [25], months: [-4, -2, 0], income: true),
            monthly("Sent to Sam – BBQ split", .transfer, 45, days: [8], months: [-3]),
            monthly("Freelance – Studio North", .salary, 1_200, days: [18], months: [-4, -1], income: true),
            monthly("Birthday gift", .gifts, 58, days: [2], months: [-2]),
            monthly("Vacation rental – Miami", .travel, 740, days: [24], months: [-3]),
            monthly("Bill pay – Dr. Patel", .bankSlip, 95, days: [10], months: [-4, -1]),

            today("Birthday dinner", .meals, 140),
            today("Concert tickets", .entertainment, 120),
            today("Grocery store – Weekly shop", .groceries, 96),
            today("Gas station – Full tank", .transportation, 48),

            yearly("IRS estimated tax", .taxes, 1_150, month: 1, day: 15),
            yearly("Vet – annual checkup", pets, 285, month: 3, day: 14, card: 1),
            yearly("IRS estimated tax", .taxes, 1_150, month: 4, day: 15),
            yearly("IRS estimated tax", .taxes, 1_150, month: 6, day: 15),
            yearly("IRS estimated tax", .taxes, 1_150, month: 9, day: 15),
            yearly("Tax refund – IRS", .taxes, 1_380, month: 4, day: 20, income: true),
            yearly("Holiday bonus", .salary, 2_500, month: 12, day: 18, income: true),
            yearly("Thanksgiving flights", .travel, 520, month: 11, day: 5, card: 1),
            yearly("Black Friday – Electronics", .miscellaneous, 320, month: 11, day: 27, card: 0),
            yearly("Christmas gifts", .gifts, 600, month: 12, day: 20, card: 0),
        ],
        earlyPaidTitle: "New refrigerator",
        cancelledTitle: "Headphones",
        refundTitleFormat: "Cancellation refund — %@",
        petsName: "Pets",
        petsLanguage: "en",
        tags: [
            Tag(name: "Essentials", categories: [
                .homeMaintenance, .bankSlip, .utilities, .market, .groceries, .healthcare,
                .transportation, .insurance, .communication, .taxes, .loans,
            ], icon: "lucide_iconHome"),
            Tag(name: "Lifestyle", categories: [
                .meals, .entertainment, .clothing, .travel, .personalCare, .gifts, .fitness,
                .subscriptions, coffee, plants,
            ], icon: "lucide_iconParty"),
        ],
        customCategories: [
            CustomCategory(category: coffee, name: "Coffee", icon: "lucide_iconCoffee", colorIndex: 1),
            CustomCategory(category: plants, name: "Plants", icon: "lucide_iconPlant", colorIndex: 4),
        ]
    )
}

// MARK: - Amounts

enum DemoAmounts {
    /// A budget or allocation figure: two significant digits (620, 3,300, 170,000).
    static func round(_ value: Double) -> Double {
        guard value > 0 else { return 0 }
        let step = pow(10, floor(log10(value)) - 1)
        return (value / step).rounded() * step
    }

    /// Major units to the minor units the ledger stores, for `currency`'s own decimal places.
    static func minor(_ value: Double, currency: String) -> Int {
        let digits = CurrencyUtils.fractionDigits(for: currency)
        return Int((value * pow(10, Double(digits))).rounded())
    }

    /// A deterministic ±15% wobble so day-to-day spending differs month to month but a reseed of
    /// the same dataset gives the same numbers.
    static func jitter(_ title: String, _ salt: Int) -> Double {
        var h: UInt64 = 1_469_598_103_934_665_603
        for byte in title.utf8 { h = (h ^ UInt64(byte)) &* 1_099_511_628_211 }
        h = (h ^ UInt64(bitPattern: Int64(salt))) &* 1_099_511_628_211
        return 0.85 + Double(h % 3_001) / 10_000
    }
}
#endif
