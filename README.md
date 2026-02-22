# Android APK Patcher & Puller

This PowerShell script (`pull_apk.ps1`) automates the process of retrieving an Android application from a device, merging split APKs, and patching it to allow user-installed CA certificates (useful for HTTP Toolkit, Charles Proxy, MITM) and removing common license checks.

## Features

1.  **Pull**: Lists installed packages on a connected ADB device and pulls all split APKs.
2.  **Merge**: Uses `APKEditor.jar` to merge split APKs (App Bundles) into a single standalone APK.
3.  **Decompile**: Uses `Apktool` to decompile the APK.
4.  **Patch**:
    *   **Network Security**: Injects `network_security_config.xml` to trust user CA certificates.
    *   **Manifest Update**: Updates `AndroidManifest.xml` to register the security config.
    *   **License Removal**: Removes `com.pairip.licensecheck` components and `CHECK_LICENSE` permissions.
5.  **Build**: Rebuilds the modified project into a new APK.
6.  **Sign**: Signs the final APK using `uber-apk-signer`.

## Prerequisites

Ensure you have the following tools in the script directory (or provide paths via arguments):

*   **Java**: Must be installed and in your system PATH.
*   **ADB**: Android Debug Bridge (`adb.exe`).
*   **Apktool**: `apktool.jar` (for decompiling/building).
*   **APKEditor**: `APKEditor.jar` (for merging split APKs).
*   **Uber Apk Signer**: `uber-apk-signer.jar` (for signing).

I will later implement automatic downloading of thesetools

## Usage

### 1. Full Workflow (Pull from Device)
Connect your device via USB/Wireless debugging.
```powershell
.\pull_apk.ps1
```

### 2. Specify Paths to Tools
If your tools are in a different directory:
```powershell
.\pull_apk.ps1 -ApkToolPath "..\Tools\apktool.jar" -UberApkSignerPath "..\Tools\uber-apk-signer.jar"
```

### 3. Skip Pulling (Use Existing Merged APK)
If you already have a merged APK and just want to patch it:
```powershell
.\pull_apk.ps1 -MergedApk ".\my-app-merged.apk"
```

### 4. Skip Pulling (Use Local Folder of Split APKs)
If you already pulled the split APKs into a folder:
```powershell
.\pull_apk.ps1 -LocalFolder ".\com.example.app"
```

---

## Manual Procedure

If you prefer to do this manually, here are the steps the script performs:

### Step 1: Pull APKs
Find the package path and pull files.
```powershell
adb shell pm path com.example.package
# For each path returned:
adb pull /data/app/~~.../base.apk ./com.example.package/base.apk
adb pull /data/app/~~.../split_config.apk ./com.example.package/split_config.apk
```

### Step 2: Merge Split APKs
Combine the base and config APKs into one.
```powershell
java -jar APKEditor.jar m -i ./com.example.package -o merged.apk
```

### Step 3: Decompile
Decode the APK resources and manifest.
```powershell
java -jar apktool.jar d -f -o ./decompiled_dir merged.apk
```

### Step 4: Inject Network Security Config
1.  **Create File**: `decompiled_dir/res/xml/network_security_config.xml`
    ```xml
    <?xml version="1.0" encoding="utf-8"?>
    <network-security-config>
        <base-config>
            <trust-anchors>
                <certificates src="system" />
                <certificates src="user" overridePins="true" />
            </trust-anchors>
        </base-config>
    </network-security-config>
    ```

2.  **Edit Manifest**: Open `decompiled_dir/AndroidManifest.xml`.
    *   Find the `<application>` tag.
    *   Add the attribute: `android:networkSecurityConfig="@xml/network_security_config"`.
    *   *Optional*: Remove `<uses-permission android:name="com.android.vending.CHECK_LICENSE" />`.
    *   *Optional*: Remove any `<activity>` or `<provider>` named `com.pairip.licensecheck...`.

### Step 5: Build
Rebuild the APK from the decompiled directory.
```powershell
java -jar apktool.jar b -f -o rebuilt.apk ./decompiled_dir
```

### Step 6: Sign
Sign the APK so it can be installed on a device.
```powershell
java -jar uber-apk-signer.jar -a rebuilt.apk --overwrite
```

### Step 7: Install
```powershell
adb install rebuilt.apk
```
