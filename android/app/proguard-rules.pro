# Keep ML Kit & Firebase ComponentRegistrars (including default constructors) for R8 full mode
-keep class com.google.mlkit.** { *; }
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}
-keep class com.google.android.libraries.barhopper.** { *; }
-keep class com.google.photos.** { *; }

# Keep media_kit Android JNI helper & reflection targets
-keep class com.alexmercerind.** { *; }
