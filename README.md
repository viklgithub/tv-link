# TV Link — Flutter Android TV Wi-Fi Remote

A cross-platform Flutter app (iOS & Android) to discover, pair, and control Android TVs on the same Wi-Fi network using mDNS/Bonjour (`_androidtvremote2._tcp`) and the Android TV Remote Protocol v2.

## Setup & Run

1. Install [Flutter](https://docs.flutter.dev/get-started/install).
2. Extract this folder and run:
   ```bash
   flutter create . --platforms=ios,android
   flutter pub get
   ```
   *(Running `flutter create .` generates the platform build files while keeping `lib/`, `pubspec.yaml`, `ios/Runner/Info.plist`, and `android/app/src/main/AndroidManifest.xml` intact.)*
3. Connect your iPhone or Android phone to the **same Wi-Fi** as your Android TV and run:
   ```bash
   flutter run
   ```
