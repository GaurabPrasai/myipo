# Targeted Flutter embedding & engine keep rules (avoids overly broad io.flutter.**)
-keep class io.flutter.embedding.android.FlutterFragmentActivity { *; }
-keep class io.flutter.embedding.engine.FlutterJNI { *; }
-keep class io.flutter.embedding.engine.plugins.** { *; }
-keep class io.flutter.plugins.GeneratedPluginRegistrant { *; }
-keep class io.flutter.view.FlutterCallbackInformation { *; }
-keep class io.flutter.app.FlutterApplication { *; }
-keep class io.flutter.plugin.common.** { *; }

# Flutter references optional Play Store deferred-components classes not used by myIpo
-dontwarn com.google.android.play.core.**

# flutter_secure_storage & Tink crypto (targeted to key managers / plugin bridge)
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-keep class com.google.crypto.tink.shaded.protobuf.** { *; }
-keepclassmembers class * extends com.google.crypto.tink.shaded.protobuf.GeneratedMessageLite {
    <fields>;
}
-dontwarn com.google.crypto.tink.**

# local_auth & AndroidX Biometric
-keep class io.flutter.plugins.localauth.** { *; }
-keep class androidx.biometric.BiometricPrompt$* { *; }
-dontwarn androidx.biometric.**

# flutter_local_notifications (reflection for scheduled notification models)
-keep class com.dexterous.flutterlocalnotifications.** { *; }
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Firebase Cloud Messaging
-keep class com.google.firebase.messaging.** { *; }
-keep class com.google.firebase.components.** { *; }
-dontwarn com.google.firebase.iid.**

# webview_flutter Android bridge
-keep class io.flutter.plugins.webviewflutter.** { *; }

# flutter_onnxruntime / ONNX Runtime Android
-keep class com.masicai.flutteronnxruntime.** { *; }
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**
