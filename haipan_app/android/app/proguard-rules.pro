# Flutter 引擎与插件通过反射/平台通道访问，保留入口与注解信息。
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.** { *; }
-keepattributes Signature
-keepattributes *Annotation*

# 保留应用主入口和原生安全存储通道所在类。
-keep class cn.gdou.xiuhong.MainActivity { *; }
-keep class cn.gdou.xiuhong.** extends android.app.Activity
-keep class cn.gdou.xiuhong.** extends android.app.Service
-keep class cn.gdou.xiuhong.** extends android.content.BroadcastReceiver

-dontwarn io.flutter.embedding.**
-dontwarn com.google.android.play.core.**
