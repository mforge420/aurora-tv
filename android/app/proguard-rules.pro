-keepclassmembers class * { @android.webkit.JavascriptInterface <methods>; }
-keepattributes JavascriptInterface
# WireGuard: the Go library calls back into these classes by name
-keep class com.wireguard.** { *; }
