package com.arthurrios.finova.auth

import android.app.Activity
import android.content.Context
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.google.firebase.FirebaseApp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.auth.FirebaseUser
import com.google.firebase.auth.GoogleAuthProvider
import com.google.firebase.auth.userProfileChangeRequest
import kotlinx.coroutines.tasks.await

/** Thrown when the person closes a sign-in picker. The UI stays quiet about it. */
class SignInCancelled : Exception()

/**
 * Firebase sign-in. Port of the sign-in half of AuthenticationManager.swift on iOS.
 * Every call throws [AuthError] or [SignInCancelled] on failure.
 */
class AuthRepository(private val context: Context) {

    private val auth: FirebaseAuth
        get() {
            // No google-services.json means no default FirebaseApp; getInstance() would crash.
            if (FirebaseApp.getApps(context).isEmpty()) throw AuthError.NotConfigured
            return FirebaseAuth.getInstance()
        }

    /** The Firebase session kept on the device, if any. Null when Firebase is not set up. */
    fun currentUser(): AuthUser? {
        if (FirebaseApp.getApps(context).isEmpty()) return null
        return FirebaseAuth.getInstance().currentUser?.toAuthUser()
    }

    /** Runs before every sign-out with the leaving account (the container resets its active space). */
    var beforeSignOut: (uid: String) -> Unit = {}

    fun signOut() {
        currentUser()?.firebaseUid?.let { runCatching { beforeSignOut(it) } }
        // Reminders in the shade belong to the account leaving: the next account's rows can reuse
        // the same ids, so the sweep could not tell them apart.
        runCatching { com.arthurrios.finova.notifications.FinovaNotifier(context).cancelAllReminders() }
        if (FirebaseApp.getApps(context).isEmpty()) return
        FirebaseAuth.getInstance().signOut()
    }

    enum class DeleteResult { Deleted, NeedsRecentLogin, NoAccount, Failed }

    /**
     * Deletes the Firebase account. Nothing local is touched here: the caller clears local data
     * only after this says [DeleteResult.Deleted], so a refused deletion loses nothing.
     */
    suspend fun deleteAccount(): DeleteResult {
        if (FirebaseApp.getApps(context).isEmpty()) return DeleteResult.NoAccount
        val user = FirebaseAuth.getInstance().currentUser ?: return DeleteResult.NoAccount
        return try {
            user.delete().await()
            DeleteResult.Deleted
        } catch (e: com.google.firebase.auth.FirebaseAuthRecentLoginRequiredException) {
            DeleteResult.NeedsRecentLogin
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            DeleteResult.Failed
        }
    }

    suspend fun signInWithEmail(email: String, password: String): AuthUser = wrap {
        auth.signInWithEmailAndPassword(email, password).await().user.toAuthUser()
    }

    /**
     * Emails a password reset link, written in the phone's language. Firebase does not say
     * whether the account exists, so returning only means the request was accepted.
     */
    suspend fun sendPasswordReset(email: String) {
        try {
            val firebaseAuth = auth
            firebaseAuth.useAppLanguage()
            firebaseAuth.sendPasswordResetEmail(email).await()
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            throw AuthError.from(e)
        }
    }

    /** Creates the account, then stores the name on the Firebase profile, like iOS. */
    suspend fun register(name: String, email: String, password: String): AuthUser = wrap {
        val user = auth.createUserWithEmailAndPassword(email, password).await().user
            ?: throw AuthError.from(IllegalStateException("Firebase returned no user"))
        // iOS carries on when the name update fails; the name is still kept locally.
        runCatching {
            user.updateProfile(userProfileChangeRequest { displayName = name }).await()
        }
        user.toAuthUser(extractedName = name)
    }

    /** Google through Credential Manager, the system account picker. */
    suspend fun signInWithGoogle(activity: Activity): AuthUser = wrap {
        val firebaseAuth = auth
        val option = GetSignInWithGoogleOption.Builder(webClientId()).build()
        val request = GetCredentialRequest.Builder().addCredentialOption(option).build()
        val credential = try {
            CredentialManager.create(activity).getCredential(activity, request).credential
        } catch (e: GetCredentialCancellationException) {
            throw SignInCancelled()
        }
        if (credential !is CustomCredential ||
            credential.type != GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL
        ) {
            throw AuthError.GoogleTokenFailure
        }
        val google = GoogleIdTokenCredential.createFrom(credential.data)
        val firebaseCredential = GoogleAuthProvider.getCredential(google.idToken, null)
        val user = firebaseAuth.signInWithCredential(firebaseCredential).await().user
        user.toAuthUser(extractedName = google.displayName)
    }

    private fun webClientId(): String {
        // Generated from google-services.json by the Google Services plugin. Looked up by name
        // so the app still compiles without that file.
        val id = context.resources.getIdentifier("default_web_client_id", "string", context.packageName)
        if (id == 0) throw AuthError.NotConfigured
        return context.getString(id)
    }

    private inline fun wrap(block: () -> AuthUser): AuthUser = try {
        block()
    } catch (e: SignInCancelled) {
        throw e
    } catch (e: Exception) {
        if (e is kotlinx.coroutines.CancellationException) throw e
        throw AuthError.from(e)
    }
}

private fun FirebaseUser?.toAuthUser(extractedName: String? = null): AuthUser {
    this ?: throw AuthError.from(IllegalStateException("Firebase returned no user"))
    // Same fallback order as iOS: the provider's name, then Firebase's, then "User".
    val name = listOf(extractedName, displayName).firstOrNull { !it.isNullOrBlank() && it != "User" }
    return AuthUser(firebaseUid = uid, name = name ?: "User", email = email.orEmpty())
}
