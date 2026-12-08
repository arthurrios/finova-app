package com.arthurrios.finova.ui.dashboard

import android.content.Context
import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalContext
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.BuiltInCategory
import com.arthurrios.finova.domain.model.BuiltInCategory.*
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.CategoryEntry
import com.arthurrios.finova.domain.model.TransactionCategory

/** A built-in's shipped name, from the iOS "category.<key>" strings. */
@get:StringRes
val BuiltInCategory.label: Int
    get() = when (this) {
    Market -> R.string.category_market
    Meals -> R.string.category_meals
    Gifts -> R.string.category_gifts
    Salary -> R.string.category_salary
    Utilities -> R.string.category_utilities
    Entertainment -> R.string.category_entertainment
    Transportation -> R.string.category_transportation
    Healthcare -> R.string.category_healthcare
    Subscriptions -> R.string.category_subscriptions
    Education -> R.string.category_education
    Travel -> R.string.category_travel
    Groceries -> R.string.category_groceries
    Insurance -> R.string.category_insurance
    Savings -> R.string.category_savings
    Investments -> R.string.category_investments
    Taxes -> R.string.category_taxes
    Loans -> R.string.category_loans
    Donations -> R.string.category_donations
    Miscellaneous -> R.string.category_miscellaneous
    Clothing -> R.string.category_clothing
    PersonalCare -> R.string.category_personal_care
    HomeMaintenance -> R.string.category_home_maintenance
    Communication -> R.string.category_communication
    Fitness -> R.string.category_fitness
    Transfer -> R.string.category_transfer
    BankSlip -> R.string.category_bank_slip
    CreditCard -> R.string.category_credit_card
    }

/**
 * Turns the untranslated name into the one shown in the phone's language (a machine translation or
 * the user's own fix). Identity until name translation is installed.
 */
object CategoryNameResolver {
    @Volatile
    var resolve: (entry: CategoryEntry, text: String) -> String = { _, text -> text }
}

/** The untranslated text a category shows: a rename or custom name, else the shipped name. */
fun CategoryEntry.sourceText(context: Context): String? =
    customName?.takeIf { it.isNotBlank() } ?: builtIn?.let { context.getString(it.label) }

/** The name to show for [category], given its catalog row (null = not known yet). */
fun categoryName(category: TransactionCategory, entry: CategoryEntry?, context: Context): String {
    if (entry == null || entry.isDeleted) {
        return category.builtIn?.let { context.getString(it.label) } ?: context.getString(R.string.categories_unknown)
    }
    val text = entry.sourceText(context) ?: return context.getString(R.string.categories_unknown)
    return CategoryNameResolver.resolve(entry, text)
}

/** The name to show, outside Compose. */
fun TransactionCategory.displayName(context: Context): String = categoryName(this, CategoryCatalog.entry(this), context)

/** The name to show; recomposes when the user renames or adds a category. */
@Composable
fun TransactionCategory.displayName(): String {
    val rows by CategoryCatalog.flow.collectAsState()
    return categoryName(this, rows.firstOrNull { it.category == this }, LocalContext.current)
}
