# Release

**Status:** no release key exists, the workflow has never run, and nothing is published. A local release build was tried with a throwaway key: it installs and starts on the emulator. A build without a key is refused.

Finish [DEPLOYMENT](DEPLOYMENT.md) first.

## 1. Create the release key (once)

Run this outside the repository. Choose a strong password when asked.

```powershell
& "$env:ProgramFiles\Android\Android Studio\jbr\bin\keytool.exe" -genkeypair -v -keystore "$HOME\build-proof-release.jks" -alias build-proof -keyalg RSA -keysize 4096 -validity 10000
& "$env:ProgramFiles\Android\Android Studio\jbr\bin\keytool.exe" -list -v -keystore "$HOME\build-proof-release.jks" -alias build-proof
```

Note the SHA-256 fingerprint from the second command.

> **Back up the key and its password in two safe places.** Android only accepts updates signed with the same key. If it is lost, every user has to uninstall the app.

## 2. Enter the GitHub settings

In the repository: **Settings > Environments > New environment > `release`**. Add yourself as a required reviewer if your plan offers it.

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | The key file as base64, see below |
| `ANDROID_STORE_PASSWORD` | Password of the key file |
| `ANDROID_KEY_ALIAS` | `build-proof` |
| `ANDROID_KEY_PASSWORD` | Password of the key, usually the same |

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\build-proof-release.jks")) | Set-Clipboard
```

| Variable | Value |
|---|---|
| `API_BASE_URL` | `https://YOUR-SERVICE.onrender.com` |
| `AUTH_BASE_URL` | `https://PROJECT_REF.supabase.co` |
| `AUTH_PUBLIC_KEY` | Supabase publishable key |
| `ANDROID_CERT_SHA256` | Fingerprint from step 1 |
| `FIREBASE_API_KEY`, `FIREBASE_APP_ID`, `FIREBASE_SENDER_ID`, `FIREBASE_PROJECT_ID` | Optional, for push messages |

## 3. Build

1. Raise `version` in `mobile/pubspec.yaml`, for example `1.0.1+2`. The number after `+` must always grow.
2. Open **Actions > Release > Run workflow**.

The workflow checks the version, the settings and that the server answers. It then runs the app tests, builds one APK for all supported processors, checks its signature against your fingerprint and prepares a **draft** release with the APK and `SHA256SUMS.txt`.

## 4. Test and publish

Download the APK from the draft and install it on a real phone. Go through the [release checks](TESTING.md#release). Only then publish the draft.

Set `RELEASE_REPOSITORY=owner/name` on the server. The app then shows new versions to users. To force an update, raise `MINIMUM_APP_BUILD`.

## Local signed build

Create `mobile/android/key.properties`. Git ignores it.

```properties
storeFile=C:/Users/YOU/build-proof-release.jks
storePassword=...
keyAlias=build-proof
keyPassword=...
```

```powershell
cd mobile
Copy-Item config/production.example.json config/production.json   # then fill in real values
flutter build apk --release --dart-define-from-file=config/production.json
Get-FileHash build\app\outputs\flutter-apk\app-release.apk -Algorithm SHA256
```

## What users do

1. Open the release page on the phone and download the APK.
2. Allow the browser to install apps when Android asks.
3. Open the file and install it.

Android 7.0 or newer is needed. Google Play Protect may show a warning, because the app isn't from the Play Store. Android is also introducing developer verification for apps installed outside the store; check the current rules before publishing.

A debug APK must never be published. It is signed with a public test key and connects to a local server.
