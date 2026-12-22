# Flutter embedding & plugin bridge
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Flutter references optional Play Store deferred-components classes not used by myipo
-dontwarn com.google.android.play.core.**

# flutter_secure_storage & Google Tink crypto
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-keep class com.google.crypto.tink.** { *; }
-dontwarn com.google.crypto.tink.**

# local_auth & AndroidX Biometric
-keep class io.flutter.plugins.localauth.** { *; }
-keep class androidx.biometric.** { *; }
-dontwarn androidx.biometric.**

# flutter_local_notifications (reflection for scheduled notifications / Gson models)
-keep class com.dexterous.flutterlocalnotifications.** { *; }
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Firebase Cloud Messaging
-keep class com.google.firebase.messaging.** { *; }
-keep class com.google.firebase.iid.** { *; }
-keep class com.google.firebase.components.** { *; }
-dontwarn com.google.firebase.iid.**
