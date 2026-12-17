package com.arthurrios.finova.data.fx

import com.arthurrios.finova.data.fx.ForeignCurrencyService.PassStep
import org.junit.Assert.assertEquals
import org.junit.Test

/** The leftover split check runs on every launch pass, also with automatic conversion off. */
class PassStepsTest {
    @Test fun conversionOffStillLogsLeftoversButConvertsNothing() =
        assertEquals(setOf(PassStep.LOG_SPLIT_LEFTOVERS), ForeignCurrencyService.passSteps(conversionAllowed = false))

    @Test fun conversionOnDoesBoth() =
        assertEquals(setOf(PassStep.LOG_SPLIT_LEFTOVERS, PassStep.CONVERT), ForeignCurrencyService.passSteps(conversionAllowed = true))
}
