# 正式包构建：R8 由 android/app/build.gradle.kts 开启，
# Dart 侧再开启符号混淆并单独保存符号表，便于崩溃回溯。
flutter build apk --release --obfuscate --split-debug-info=build/symbols
