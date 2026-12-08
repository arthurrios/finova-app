# Project-specific R8 rules.

# Credential Manager finds its Play services provider by reflection (Google sign-in). Without this,
# R8 removes it and release builds fail to show the account picker.
-if class androidx.credentials.CredentialManager
-keep class androidx.credentials.playservices.** {
  *;
}

# PDF import (pdfbox-android): the JPEG 2000 decoder is an optional dependency it never needs for text.
-dontwarn com.gemalto.jp2.JP2Decoder
-dontwarn com.gemalto.jp2.JP2Encoder
