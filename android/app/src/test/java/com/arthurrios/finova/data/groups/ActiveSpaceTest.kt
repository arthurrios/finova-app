package com.arthurrios.finova.data.groups

import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The space the app shows and writes (iOS `ActiveSpace`). */
class ActiveSpaceTest {
    private val casa = FamilyGroup(id = "G1", name = "Casa", ownerUid = "ana", ownerName = "Ana").let { g ->
        g.copy(members = g.members + GroupMember("bruno", "Bruno"))
    }

    private class MapStore : ActiveSpace.Store {
        val map = mutableMapOf<String, String>()
        override fun get(key: String) = map[key]
        override fun set(key: String, value: String?) { if (value == null) map.remove(key) else map[key] = value }
    }

    @Test fun theActiveSpaceStartsPersonalAndFallsBackWhenTheGroupIsGone() {
        val store = MapStore()
        val member = mutableSetOf("G1")
        fun make() = ActiveSpace("bruno", store, { it in member }, { g -> { a -> GroupRules.decide(a, "bruno", casa, true) } })
        val active = make()
        assertNull("a new login starts personal", active.groupId)
        assertFalse("a group this login is not in is refused", active.switchTo("G9"))
        assertNull(active.groupId)
        assertTrue(active.switchTo("G1"))
        assertEquals("G1", active.current().groupId)
        assertEquals("bruno", active.current().uid)
        assertEquals("kept for the next app start", "G1", make().groupId)

        member.clear() // removed from the group, or it was deleted
        assertEquals("a stored pick is checked again at start", null, make().groupId)
        active.recheck()
        assertNull(active.groupId)
        assertTrue(store.map.isEmpty())
    }

    @Test fun aGroupTheyCameBackToOpensByItself() {
        val store = MapStore()
        val member = mutableSetOf<String>()
        val active = ActiveSpace("bruno", store, { it in member }, { { GroupRules.decide(it, "bruno", casa, true) } })
        active.openLater("G1")
        active.openWaiting()
        assertNull("the owner's phone did not answer yet", active.groupId)
        member += "G1"
        active.recheck()
        assertNull("a sync never opens it: a personal entry may be half typed", active.groupId)
        active.openWaiting()
        assertEquals("G1", active.groupId)
        active.switchTo(null)
        active.openWaiting()
        assertNull("only once", active.groupId)
    }

    @Test fun signOutResetsTheActiveSpaceToPersonal() {
        val store = MapStore()
        val active = ActiveSpace("bruno", store, { true }, { { GroupRules.decide(it, "bruno", casa, true) } })
        active.switchTo("G1")
        active.reset()
        assertNull(active.groupId)
        assertNull("the next login of this account starts personal too", ActiveSpace("bruno", store, { true }, { { GroupRules.decide(it, "bruno", casa, true) } }).groupId)
    }
}
