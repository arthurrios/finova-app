package com.arthurrios.finova.ui.dashboard

import androidx.annotation.DrawableRes
import androidx.compose.ui.graphics.Color
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.BuiltInCategory
import com.arthurrios.finova.domain.model.BuiltInCategory.*
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.tags.AllocationTagPalette
import com.arthurrios.finova.ui.theme.FinovaColors

/**
 * The icons a category can pick, keyed by the iOS asset name the table stores ("lucide_iconMarket"),
 * so a row means the same icon on both platforms. Order = the picker grid.
 */
object CategoryIconLibrary {
    val icons: List<Pair<String, Int>> = listOf(
        "lucide_iconMarket" to R.drawable.ic_lucide_icon_market,
        "lucide_iconMeals" to R.drawable.ic_lucide_icon_meals,
        "lucide_iconGifts" to R.drawable.ic_lucide_icon_gifts,
        "lucide_iconSalary" to R.drawable.ic_lucide_icon_salary,
        "lucide_iconUtilities" to R.drawable.ic_lucide_icon_utilities,
        "lucide_iconEntertainment" to R.drawable.ic_lucide_icon_entertainment,
        "lucide_iconTransportation" to R.drawable.ic_lucide_icon_transportation,
        "lucide_iconHealthcare" to R.drawable.ic_lucide_icon_healthcare,
        "lucide_iconSubscriptions" to R.drawable.ic_lucide_icon_subscriptions,
        "lucide_iconEducation" to R.drawable.ic_lucide_icon_education,
        "lucide_iconTravel" to R.drawable.ic_lucide_icon_travel,
        "lucide_iconGroceries" to R.drawable.ic_lucide_icon_groceries,
        "lucide_iconInsurance" to R.drawable.ic_lucide_icon_insurance,
        "lucide_iconSavings" to R.drawable.ic_lucide_icon_savings,
        "lucide_iconInvestments" to R.drawable.ic_lucide_icon_investments,
        "lucide_iconTaxes" to R.drawable.ic_lucide_icon_taxes,
        "lucide_iconLoans" to R.drawable.ic_lucide_icon_loans,
        "lucide_iconDonations" to R.drawable.ic_lucide_icon_donations,
        "lucide_iconClothing" to R.drawable.ic_lucide_icon_clothing,
        "lucide_iconPersonalCare" to R.drawable.ic_lucide_icon_personal_care,
        "lucide_iconHomeMaintenance" to R.drawable.ic_lucide_icon_home_maintenance,
        "lucide_iconCommunication" to R.drawable.ic_lucide_icon_communication,
        "lucide_iconFitness" to R.drawable.ic_lucide_icon_fitness,
        "lucide_iconBankSlip" to R.drawable.ic_lucide_icon_bank_slip,
        "lucide_iconCreditCard" to R.drawable.ic_lucide_icon_credit_card,
        "lucide_iconDollar" to R.drawable.ic_lucide_icon_dollar,
    )
    private val byAsset = icons.toMap()

    @DrawableRes
    fun drawable(asset: String?): Int? = asset?.let(byAsset::get)

    /** The iOS asset name of a built-in's own icon (miscellaneous and transfer use the dollar). */
    fun defaultAsset(builtIn: BuiltInCategory): String {
        val generated = "lucide_icon" + builtIn.key.replaceFirstChar { it.uppercase() }
        return if (generated in byAsset) generated else "lucide_iconDollar"
    }
}

/**
 * Port of `BuiltInCategory.defaultIconName`: the Lucide icon named after the category, a
 * direction-aware icon for transfers, and the dollar icon when no icon exists (miscellaneous).
 */
@DrawableRes
fun BuiltInCategory.defaultIcon(type: TransactionType): Int = when (this) {
    CreditCard -> R.drawable.ic_lucide_icon_credit_card
    Transfer -> if (type == TransactionType.Income) R.drawable.ic_lucide_icon_transfer_down else R.drawable.ic_lucide_icon_transfer_up
    Market -> R.drawable.ic_lucide_icon_market
    Meals -> R.drawable.ic_lucide_icon_meals
    Gifts -> R.drawable.ic_lucide_icon_gifts
    Salary -> R.drawable.ic_lucide_icon_salary
    Utilities -> R.drawable.ic_lucide_icon_utilities
    Entertainment -> R.drawable.ic_lucide_icon_entertainment
    Transportation -> R.drawable.ic_lucide_icon_transportation
    Healthcare -> R.drawable.ic_lucide_icon_healthcare
    Subscriptions -> R.drawable.ic_lucide_icon_subscriptions
    Education -> R.drawable.ic_lucide_icon_education
    Travel -> R.drawable.ic_lucide_icon_travel
    Groceries -> R.drawable.ic_lucide_icon_groceries
    Insurance -> R.drawable.ic_lucide_icon_insurance
    Savings -> R.drawable.ic_lucide_icon_savings
    Investments -> R.drawable.ic_lucide_icon_investments
    Taxes -> R.drawable.ic_lucide_icon_taxes
    Loans -> R.drawable.ic_lucide_icon_loans
    Donations -> R.drawable.ic_lucide_icon_donations
    Clothing -> R.drawable.ic_lucide_icon_clothing
    PersonalCare -> R.drawable.ic_lucide_icon_personal_care
    HomeMaintenance -> R.drawable.ic_lucide_icon_home_maintenance
    Communication -> R.drawable.ic_lucide_icon_communication
    Fitness -> R.drawable.ic_lucide_icon_fitness
    BankSlip -> R.drawable.ic_lucide_icon_bank_slip
    Miscellaneous -> R.drawable.ic_lucide_icon_dollar
}

/** The icon to show: the one the user picked, else the built-in's own, else the dollar. */
@DrawableRes
fun TransactionCategory.icon(type: TransactionType): Int =
    CategoryIconLibrary.drawable(CategoryCatalog.entry(this)?.iconAsset)
        ?: builtIn?.defaultIcon(type)
        ?: R.drawable.ic_lucide_icon_dollar

/** The icon tint: the colour the user picked (the palette's dark tone), else the app's magenta. */
val TransactionCategory.tint: Color
    get() = CategoryCatalog.entry(this)?.colorIndex
        ?.takeIf { it in AllocationTagPalette.entries.indices }
        ?.let { Color(AllocationTagPalette.entries[it].ink) }
        ?: FinovaColors.MainMagenta
