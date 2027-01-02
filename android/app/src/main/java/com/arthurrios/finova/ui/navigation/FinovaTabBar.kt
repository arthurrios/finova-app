package com.arthurrios.finova.ui.navigation

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AccountBalanceWallet
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.FloatingActionButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType

enum class FinovaTab(val route: String, val label: Int, val icon: ImageVector) {
    Home(Routes.DASHBOARD, R.string.tab_home, Icons.Outlined.Home),
    Budgets(Routes.BUDGETS_TAB, R.string.tab_budgets, Icons.Outlined.BarChart),
    Wallets(Routes.WALLETS, R.string.tab_wallets, Icons.Outlined.AccountBalanceWallet),
    Profile(Routes.PROFILE, R.string.tab_profile, Icons.Outlined.Person),
}

/**
 * The 2.0 tab bar: Home, Budgets, +, Wallets, Profile. iOS draws FinovaTabBar; Android uses the
 * Material 3 NavigationBar with the + in the middle slot.
 */
@Composable
fun FinovaTabBar(
    current: FinovaTab?,
    onSelect: (FinovaTab) -> Unit,
    onAdd: () -> Unit,
    /** Family groups: this member may not add transactions in the group (a lock on the +). */
    addLocked: Boolean = false,
) {
    NavigationBar(containerColor = FinovaColors.Gray100, tonalElevation = 0.dp) {
        val colors = NavigationBarItemDefaults.colors(
            selectedIconColor = FinovaColors.MainMagenta,
            selectedTextColor = FinovaColors.MainMagenta,
            indicatorColor = FinovaColors.LowMagenta,
            unselectedIconColor = FinovaColors.Gray500,
            unselectedTextColor = FinovaColors.Gray500,
        )
        @Composable
        fun item(tab: FinovaTab, target: CoachMarkTarget? = null) = NavigationBarItem(
            selected = current == tab,
            onClick = { onSelect(tab) },
            icon = { Icon(tab.icon, contentDescription = null) },
            label = {
                // Five names share one row: beyond this size they would be cut.
                val density = LocalDensity.current
                CompositionLocalProvider(LocalDensity provides Density(density.density, density.fontScale.coerceAtMost(1.3f))) {
                    Text(stringResource(tab.label), style = FinovaType.TextXS, maxLines = 1)
                }
            },
            colors = colors,
            modifier = if (target != null) Modifier.coachMarkTarget(target, enabled = current == FinovaTab.Home) else Modifier,
        )
        item(FinovaTab.Home)
        item(FinovaTab.Budgets, CoachMarkTarget.DashboardBudgetsTab)
        Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
            FloatingActionButton(
                onClick = onAdd,
                shape = CircleShape,
                containerColor = FinovaColors.MainMagenta,
                contentColor = FinovaColors.Gray100,
                elevation = FloatingActionButtonDefaults.elevation(defaultElevation = 2.dp),
                modifier = Modifier.size(52.dp).coachMarkTarget(CoachMarkTarget.DashboardAdd, enabled = current == FinovaTab.Home),
            ) {
                com.arthurrios.finova.ui.groups.LockBadged(locked = addLocked) {
                    Icon(painterResource(R.drawable.ic_plus), contentDescription = stringResource(R.string.dashboard_add_transaction))
                }
            }
        }
        item(FinovaTab.Wallets, CoachMarkTarget.DashboardWallets)
        item(FinovaTab.Profile)
    }
}
