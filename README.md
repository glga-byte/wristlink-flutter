# WristLink Flutter

WristLink is a Flutter app for sending short, useful data from a smartphone to Garmin watches.

This repository contains only the Flutter mobile app. Garmin Connect IQ watch app logic is developed separately.

## Development

Run the app locally with the development flavor:

```sh
flutter run --flavor dev
flutter build apk --debug --flavor dev
flutter build ios --no-codesign --flavor dev
```

Production and CI builds use the production flavor:

```sh
flutter build apk --debug --flavor prod
flutter build ios --no-codesign --flavor prod
```

### Android Gradle launcher

Run direct Android Gradle tasks through the JDK-aware launcher:

```sh
dart run tool/android_gradle.dart testDevDebugUnitTest testProdDebugUnitTest
```

It accepts any Gradle tasks, uses JDK 17 or 21 from `JAVA_HOME` or Flutter, and
needs no local Codex configuration. If Flutter has no supported JDK, configure
one with:

```sh
flutter config --jdk-dir="/path/to/jdk"
```

### Google Maps API keys

Follow Google's
[Maps SDK for Android setup guide](https://developers.google.com/maps/documentation/android-sdk/get-api-key)
to enable billing and create a restricted API key. Then create the local config:

```sh
cp config/wristlink-maps.example.xcconfig \
  config/wristlink-maps.local.xcconfig
```

Replace the example values with the dev/prod keys. The local file is ignored by Git; rebuild the app after changing it.

### Connect IQ app UUIDs

The Connect IQ companion app UUID is selected by flavor through `WRISTLINK_CONNECT_IQ_APP_UUID`. Replace the committed placeholder UUIDs in `config/wristlink-flavors.xcconfig` with the real development and production Garmin Connect IQ app UUIDs when they are available.

### Connect IQ simulator on Android DEV

1. Start an Android emulator and confirm it is connected with `adb devices`.
2. Run the phone app and forward the simulator's ADB port from another terminal.

   ```sh
   flutter run --flavor dev
   adb forward tcp:7381 tcp:7381
   ```

   If more than one device is connected, select the emulator with `flutter run -d <emulator-id> --flavor dev` and `adb -s <emulator-id> forward tcp:7381 tcp:7381`.
3. In WristLink, open **Settings → Developer Tools** and enable **Connect IQ Simulator**. The switch defaults to wireless, applies immediately, and is remembered when WristLink restarts. Garmin Connect is optional for tethered mode.
4. Open the Connect IQ simulator and run the WristLink DEV watch app built from the companion repository. Its app UUID must match the DEV UUID in `config/wristlink-flavors.xcconfig`. In the simulator's **adb Connection** menu, select **Start**.
5. In WristLink, open **Devices** and check that the simulator becomes the ready default target. Submit a point through the normal send flow and confirm it appears in the watch app and is marked **Sent** in the phone's queue after the watch acknowledges it.

If the simulator disconnects, select **adb Connection → Start** again after WristLink is in simulator mode and the DEV watch app is running. Reapply the ADB forward if the emulator restarted or reconnected. If **Refresh** in WristLink's Devices tab leaves a stale connection state, switch simulator mode off and back on, then start the ADB connection again. Turning the switch off restores the previous physical watch selection. Queued points retain their original target and can resume when that transport is active and ready.

Developer Tools and tethered mode are available only in Android `dev`. See [Garmin's ADB simulator setup](https://developer.garmin.com/connect-iq/articles/core-topics/Communicating_with_Mobile_Apps.html).

### Verification

Run the baseline checks with:

```sh
dart format .
flutter analyze
flutter test
```
