package com.arthurrios.finova.purchases

import com.arthurrios.finova.data.purchases.Gift
import com.arthurrios.finova.data.purchases.GiftFetchResult
import com.arthurrios.finova.data.purchases.GiftList
import com.arthurrios.finova.domain.purchases.EntitlementPolicy
import com.arthurrios.finova.domain.purchases.PlanTier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The gift list (docs/gift-list.md): Firestore doc parsing, expiry, revoke and the store mix. */
class GiftListTest {
    private val now = java.time.Instant.parse("2026-12-16T12:00:00Z").toEpochMilli()
    private val day = 24L * 60 * 60 * 1000

    // Firestore REST pretty-prints its answers.
    private fun doc(fields: String) = """
        {
          "name": "projects/p/databases/(default)/documents/gifts/a@b.com",
          "fields": {
            $fields
          },
          "createTime": "2026-12-16T10:00:00.123456Z"
        }
    """.trimIndent()

    @Test fun plusWithNoEnd() {
        val g = GiftList.parse(doc(""""note": { "stringValue": "Mom" }, "tier": { "stringValue": "plus" }"""), now)
        assertEquals(Gift(PlanTier.PLUS, null, now), g)
    }

    @Test fun familyOwnsAGroupLikeOnIphone() {
        val body = doc(""""tier": { "stringValue": " Family " }""")
        assertEquals(PlanTier.FAMILY_OWNER, GiftList.parse(body, now)?.tier)
        // With the code switch off it falls back to Plus.
        assertEquals(PlanTier.PLUS, GiftList.parse(body, now, familyOffered = false)?.tier)
    }

    @Test fun untilWithAndWithoutFraction() {
        val a = GiftList.parse(doc(""""tier": {"stringValue": "plus"}, "until": {"timestampValue": "2027-03-01T03:00:00Z"}"""), now)
        val b = GiftList.parse(doc(""""tier": {"stringValue": "plus"}, "until": {"timestampValue": "2027-03-01T03:00:00.250Z"}"""), now)
        assertEquals(java.time.Instant.parse("2027-03-01T03:00:00Z").toEpochMilli(), a?.untilMillis)
        assertEquals(java.time.Instant.parse("2027-03-01T03:00:00.250Z").toEpochMilli(), b?.untilMillis)
    }

    @Test fun unknownTierBrokenDateOrEndedGiveNothing() {
        assertNull(GiftList.parse(doc(""""tier": {"stringValue": "gold"}"""), now))
        assertNull(GiftList.parse(doc(""""note": {"stringValue": "no tier"}"""), now))
        assertNull(GiftList.parse(doc(""""tier": {"stringValue": "plus"}, "until": {"timestampValue": "soon"}"""), now))
        assertNull(GiftList.parse(doc(""""tier": {"stringValue": "plus"}, "until": {"timestampValue": "2026-12-01T00:00:00Z"}"""), now))
        assertNull(GiftList.parse("not json", now))
        // A note that quotes a tier is not the tier.
        assertNull(GiftList.parse(doc(""""note": {"stringValue": "say \"tier\": {\"stringValue\": \"plus\"}"}"""), now))
    }

    @Test fun answers() {
        val ok = doc(""""tier": {"stringValue": "plus"}""")
        assertEquals(GiftFetchResult.Found(Gift(PlanTier.PLUS, null, now)), GiftList.interpret(200, ok, now))
        assertEquals("doc removed = gift revoked", GiftFetchResult.None, GiftList.interpret(404, "", now))
        assertEquals("rules said no", GiftFetchResult.None, GiftList.interpret(403, "", now))
        assertEquals("keep the remembered gift", GiftFetchResult.Failed, GiftList.interpret(503, "", now))
    }

    @Test fun documentAddress() {
        assertEquals(
            "https://firestore.googleapis.com/v1/projects/mybudget-9ac94/databases/(default)/documents/gifts/ana.silva+t@gmail.com",
            GiftList.documentUrl("mybudget-9ac94", GiftList.documentId(" Ana.Silva+t@Gmail.com ")),
        )
        // A uid keeps its case.
        assertEquals(
            "https://firestore.googleapis.com/v1/projects/p/databases/(default)/documents/gifts/AbC123xyz",
            GiftList.documentUrl("p", "AbC123xyz"),
        )
        assertNull(GiftList.documentUrl("p", "  "))
    }

    @Test fun emailDocAndUidDocTogether() {
        val plus = GiftFetchResult.Found(Gift(PlanTier.PLUS, now + day, now))
        val plusLonger = GiftFetchResult.Found(Gift(PlanTier.PLUS, null, now))
        val family = GiftFetchResult.Found(Gift(PlanTier.FAMILY_OWNER, now + day, now))
        // Apple "Hide My Email": no email doc, the uid doc counts.
        assertEquals(plus, GiftList.merge(listOf(GiftFetchResult.None, plus)))
        assertEquals(family, GiftList.merge(listOf(plusLonger, family)))
        assertEquals("same tier: the later end", plusLonger, GiftList.merge(listOf(plus, plusLonger)))
        assertEquals("a found gift beats a failure", plus, GiftList.merge(listOf(GiftFetchResult.Failed, plus)))
        assertEquals("keep the remembered gift", GiftFetchResult.Failed, GiftList.merge(listOf(GiftFetchResult.None, GiftFetchResult.Failed)))
        assertEquals(GiftFetchResult.None, GiftList.merge(listOf(GiftFetchResult.None, GiftFetchResult.None)))
    }

    @Test fun encodeDecode() {
        val g = Gift(PlanTier.PLUS, now + day, now)
        assertEquals(g, GiftList.decode(GiftList.encode(g)))
        val forever = Gift(PlanTier.FAMILY_OWNER, null, now)
        assertEquals(forever, GiftList.decode(GiftList.encode(forever)))
        assertNull(GiftList.decode("junk"))
    }

    @Test fun expiryAndOfflineLimit() {
        assertEquals(PlanTier.PLUS, EntitlementPolicy.giftTier(PlanTier.PLUS, now + 5 * day, now, now + 4 * day))
        assertNull("ends on its date", EntitlementPolicy.giftTier(PlanTier.PLUS, now + 5 * day, now, now + 5 * day))
        assertEquals(PlanTier.PLUS, EntitlementPolicy.giftTier(PlanTier.PLUS, null, now, now + 13 * day))
        assertNull("not checked for 14 days", EntitlementPolicy.giftTier(PlanTier.PLUS, null, now, now + 14 * day))
    }

    @Test fun higherOfTheTwoWins() {
        assertEquals(PlanTier.PLUS to true, EntitlementPolicy.combine(null, PlanTier.PLUS))
        assertEquals(PlanTier.PLUS to true, EntitlementPolicy.combine(PlanTier.FREE, PlanTier.PLUS))
        assertEquals("a buyer shows as a buyer", PlanTier.PLUS to false, EntitlementPolicy.combine(PlanTier.PLUS, PlanTier.PLUS))
        assertEquals(PlanTier.FAMILY_OWNER to false, EntitlementPolicy.combine(PlanTier.FAMILY_OWNER, PlanTier.PLUS))
        assertEquals(PlanTier.FREE to false, EntitlementPolicy.combine(PlanTier.FREE, null))
    }

    @Test fun giftOpensPlus() {
        val (tier, fromGift) = EntitlementPolicy.combine(PlanTier.FREE, PlanTier.PLUS)
        val s = EntitlementPolicy.State(tier = tier, planFromGift = fromGift, nowMillis = now)
        assertTrue(EntitlementPolicy.hasPlus(s))
        assertTrue(EntitlementPolicy.hidesAds(s))
        assertTrue(EntitlementPolicy.canSync(s))
        assertFalse(EntitlementPolicy.canOwnGroup(s))
    }
}
