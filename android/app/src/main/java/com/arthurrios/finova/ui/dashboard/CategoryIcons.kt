package com.arthurrios.finova.ui.dashboard

import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.compose.ui.graphics.Color
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.BuiltInCategory
import com.arthurrios.finova.domain.model.BuiltInCategory.*
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.tags.AllocationTagPalette
import com.arthurrios.finova.ui.tags.iconColor
import com.arthurrios.finova.ui.theme.FinovaColors

/** One icon of the picker: the iOS asset name the table stores, its drawable and its search words. */
internal data class CategoryIcon(val asset: String, @DrawableRes val drawable: Int, val keywords: String)

/** One titled group of the picker. The table is generated: see tools/category-icons/icons.json. */
internal data class CategoryIconGroup(val id: String, @StringRes val title: Int, val icons: List<CategoryIcon>)

/**
 * The icons a category can pick, keyed by the iOS asset name the table stores ("lucide_iconMarket"),
 * so a row means the same icon on both platforms. Order = the picker grid, group by group.
 */
object CategoryIconLibrary {
    internal val groups: List<CategoryIconGroup> get() = categoryIconGroups

    /**
     * The groups with only the icons that match every typed word (iOS `CategoryIconLibrary.search`).
     * A typed word matches the start of a search word ("car" finds "car" and "cart", not "scar"), or a
     * whole word of the group's title. Accents and case are ignored. Empty text: every group.
     */
    internal fun search(text: String, titleOf: (CategoryIconGroup) -> String): List<CategoryIconGroup> {
        val typed = words(text)
        if (typed.isEmpty()) return groups
        return groups.mapNotNull { group ->
            val title = words(titleOf(group)).toSet()
            val found = group.icons.filter { icon ->
                val keywords = words(icon.keywords)
                typed.all { word -> word in title || keywords.any { it.startsWith(word) } }
            }
            if (found.isEmpty()) null else group.copy(icons = found)
        }
    }

    private fun words(text: String): List<String> =
        java.text.Normalizer.normalize(text.lowercase(), java.text.Normalizer.Form.NFD)
            .replace(MARKS, "").split(SEPARATORS).filter { it.isNotEmpty() }

    private val MARKS = Regex("\\p{M}+")
    private val SEPARATORS = Regex("[^\\p{L}\\p{N}]+")

    val icons: List<Pair<String, Int>> = categoryIconGroups.flatMap { group -> group.icons.map { it.asset to it.drawable } }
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

/** The icon tint: the colour the user picked (the palette's icon tone), else the app's icon magenta. */
val TransactionCategory.tint: Color
    get() = CategoryCatalog.entry(this)?.colorIndex
        ?.takeIf { it in AllocationTagPalette.entries.indices }
        ?.let { AllocationTagPalette.entries[it].iconColor }
        ?: FinovaColors.IconAccent
