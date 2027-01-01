package com.arthurrios.finova.domain.groups

/**
 * This phone's note that a group here has holes until it was read again from the start (the same key as iOS).
 *
 * Rows of a person whose phone was not known are refused. Once that person counts again, the whole group is
 * read once more, a moment after the first read was saved. In between a month of a repeat can be missing: if
 * the app made it then, everyone would get it twice (seen on two iPhones, 2027-01-01). So while the note is
 * there no rows are made by the app ([GroupAction.GenerateRows]), and a run that was cut off starts over.
 */
object GroupReread {
    private fun key(groupId: String, account: String) = "group_repull:$groupId:$account"
    fun isOwed(groupId: String, account: String, local: GroupLocalSpace): Boolean = local.state(key(groupId, account)) != null
    fun start(groupId: String, account: String, local: GroupLocalSpace) = local.setState(key(groupId, account), "1")

    /**
     * Versions before 33 left out what a former member made when they read a group after that person left: such a
     * phone reads the group from the start once.
     */
    private fun formerKey(groupId: String, account: String) = "group_former_read:$groupId:$account"
    fun owesFormer(groupId: String, account: String, local: GroupLocalSpace): Boolean =
        local.state(formerKey(groupId, account)) == null && local.loadMembers(groupId).any { it.isRemoved }
    fun noteFormer(groupId: String, account: String, local: GroupLocalSpace) {
        if (local.state(formerKey(groupId, account)) == null) local.setState(formerKey(groupId, account), "1")
    }

    fun end(groupId: String, account: String, local: GroupLocalSpace) = local.setState(key(groupId, account), null)
}
