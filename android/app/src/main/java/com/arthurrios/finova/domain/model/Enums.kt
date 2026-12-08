package com.arthurrios.finova.domain.model

/** Stored as the lowercase key, like iOS (`"income"` / `"expense"`). */
enum class TransactionType(val key: String) {
    Income("income"),
    Expense("expense");

    companion object {
        /** Unknown or empty values read as expense, as on iOS. */
        fun fromKey(key: String?): TransactionType = entries.firstOrNull { it.key.equals(key, ignoreCase = true) } ?: Expense
    }
}

/** How a date that lands on a weekend moves. Port of BusinessDayRule.swift. */
enum class BusinessDayRule(val key: String) {
    Exact("exact"),
    NextBusinessDay("nextBusinessDay"),
    PreviousBusinessDay("previousBusinessDay");

    companion object {
        /** Null or unknown reads as exact (`BusinessDayRule.fromStored`). */
        fun fromKey(key: String?): BusinessDayRule = entries.firstOrNull { it.key == key } ?: Exact
    }
}

/**
 * The 27 categories the app ships, in the iOS order. [key] is what the database stores (the Swift
 * case name). Port of BuiltInCategory in TransactionModel.swift.
 */
enum class BuiltInCategory(val key: String) {
    Market("market"),
    Meals("meals"),
    Gifts("gifts"),
    Salary("salary"),
    Utilities("utilities"),
    Entertainment("entertainment"),
    Transportation("transportation"),
    Healthcare("healthcare"),
    Subscriptions("subscriptions"),
    Education("education"),
    Travel("travel"),
    Groceries("groceries"),
    Insurance("insurance"),
    Savings("savings"),
    Investments("investments"),
    Taxes("taxes"),
    Loans("loans"),
    Donations("donations"),
    Miscellaneous("miscellaneous"),
    Clothing("clothing"),
    PersonalCare("personalCare"),
    HomeMaintenance("homeMaintenance"),
    Communication("communication"),
    Fitness("fitness"),
    Transfer("transfer"),
    BankSlip("bankSlip"),
    CreditCard("creditCard");

    companion object {
        /** The exact key, then the "category.<key>" localization key, then a case-insensitive key. */
        fun of(raw: String?): BuiltInCategory? {
            if (raw.isNullOrEmpty()) return null
            entries.firstOrNull { it.key == raw }?.let { return it }
            val stripped = raw.removePrefix("category.")
            entries.firstOrNull { it.key == stripped }?.let { return it }
            return entries.firstOrNull { it.key.equals(stripped, ignoreCase = true) }
        }
    }
}

/**
 * A category: the key the database stores. A built-in (`TransactionCategory.Market`) or one the
 * user made (`custom_<uuid>`). Port of the iOS `TransactionCategory` struct (custom categories, 2.0).
 *
 * The invariant: a non-empty key read from storage is never replaced, even when the catalog does
 * not know it yet. Re-filing an unknown key under miscellaneous and saving it back would lose the
 * user's category for good.
 */
class TransactionCategory private constructor(val key: String) {
    val builtIn: BuiltInCategory? get() = BuiltInCategory.entries.firstOrNull { it.key == key }
    val isBuiltIn: Boolean get() = builtIn != null

    override fun equals(other: Any?): Boolean = other is TransactionCategory && other.key == key
    override fun hashCode(): Int = key.hashCode()
    override fun toString(): String = key

    companion object {
        fun of(builtIn: BuiltInCategory): TransactionCategory = TransactionCategory(builtIn.key)

        val Market = of(BuiltInCategory.Market)
        val Meals = of(BuiltInCategory.Meals)
        val Gifts = of(BuiltInCategory.Gifts)
        val Salary = of(BuiltInCategory.Salary)
        val Utilities = of(BuiltInCategory.Utilities)
        val Entertainment = of(BuiltInCategory.Entertainment)
        val Transportation = of(BuiltInCategory.Transportation)
        val Healthcare = of(BuiltInCategory.Healthcare)
        val Subscriptions = of(BuiltInCategory.Subscriptions)
        val Education = of(BuiltInCategory.Education)
        val Travel = of(BuiltInCategory.Travel)
        val Groceries = of(BuiltInCategory.Groceries)
        val Insurance = of(BuiltInCategory.Insurance)
        val Savings = of(BuiltInCategory.Savings)
        val Investments = of(BuiltInCategory.Investments)
        val Taxes = of(BuiltInCategory.Taxes)
        val Loans = of(BuiltInCategory.Loans)
        val Donations = of(BuiltInCategory.Donations)
        val Miscellaneous = of(BuiltInCategory.Miscellaneous)
        val Clothing = of(BuiltInCategory.Clothing)
        val PersonalCare = of(BuiltInCategory.PersonalCare)
        val HomeMaintenance = of(BuiltInCategory.HomeMaintenance)
        val Communication = of(BuiltInCategory.Communication)
        val Fitness = of(BuiltInCategory.Fitness)
        val Transfer = of(BuiltInCategory.Transfer)
        val BankSlip = of(BuiltInCategory.BankSlip)
        val CreditCard = of(BuiltInCategory.CreditCard)

        /** The 27, in the shipped order. */
        val builtIns: List<TransactionCategory> get() = BuiltInCategory.entries.map(::of)

        /** The user's shown categories, in their order (the 27 until the catalog loads). */
        val entries: List<TransactionCategory> get() = CategoryCatalog.visible

        /** Every user-made key starts with this. */
        const val CUSTOM_PREFIX = "custom_"

        /**
         * Read for stored rows, same order as iOS: empty is miscellaneous; a built-in in any legacy
         * spelling maps to it; any other key is kept as it is.
         */
        fun fromKey(raw: String?): TransactionCategory {
            if (raw.isNullOrEmpty()) return Miscellaneous
            BuiltInCategory.of(raw)?.let { return of(it) }
            return TransactionCategory(raw)
        }

        /** Read for outside sources (import rules, a model's answer): a built-in or a live catalog key, else null. */
        fun lookup(raw: String?): TransactionCategory? {
            if (raw.isNullOrEmpty()) return null
            BuiltInCategory.of(raw)?.let { return of(it) }
            return CategoryCatalog.all.firstOrNull { it.category.key == raw }?.category
        }
    }
}
