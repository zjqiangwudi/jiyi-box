# Keep JNI classes & fields invoked from Rust `rustls-platform-verifier`
-keep class org.rustls.platformverifier.** { *; }

# Keep MainActivity native JNI entrypoint
-keepclassmembers class io.jiyibox.jiyi_box.MainActivity {
    native <methods>;
    public static native <methods>;
    private static native <methods>;
}
