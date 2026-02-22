param(
    [string]$AdbPath = ".\adb.exe",
    [string]$ApkEditorPath = ".\APKEditor.jar",
    [string]$ApkToolPath = ".\apktool.jar",
    [string]$UberApkSignerPath = ".\uber-apk-signer.jar",
    [string]$LocalFolder = "",     # If provided, skips pulling and uses this folder to merge
    [string]$MergedApk = "",       # If provided, skips pull and merge, starts at decompile
    [string]$DecompiledDir = "",   # If provided, skips pull/merge/decompile and starts at injection
    [string]$DeviceId = ""         # Optional: Specific device serial number
)

# Function to check for executable availability
function Get-ExecutablePath {
    param([string]$Path, [string]$Name)
    if (Test-Path $Path) { return $Path }
    if (Get-Command $Name -ErrorAction SilentlyContinue) { return $Name }
    return $null
}

# --- Initial State ---
$ResolvedAdb = Get-ExecutablePath -Path $AdbPath -Name "adb"
$Global:AdbCommand = $ResolvedAdb
$Global:AdbArgsPrefix = @()
$targetFolder = ""
$packageName = ""
$mergedApkPath = ""
$decompiledPath = ""
$shouldMerge = $true
$shouldDecompile = $true

# --- Mode Logic ---

if ($DecompiledDir) {
    if (-not (Test-Path $DecompiledDir)) { Write-Error "Dir '$DecompiledDir' not found."; exit 1 }
    $decompiledPath = $DecompiledDir
    $shouldMerge = $false
    $shouldDecompile = $false
    $packageName = (Split-Path $DecompiledDir -Leaf) -replace "-decompiled$", ""
    Write-Host "Using existing decompiled directory: $decompiledPath" -ForegroundColor Green
} elseif ($MergedApk) {
    if (-not (Test-Path $MergedApk)) { Write-Error "APK '$MergedApk' not found."; exit 1 }
    $mergedApkPath = $MergedApk
    $shouldMerge = $false
    $shouldDecompile = $true
    $packageName = (Split-Path $MergedApk -Leaf) -replace "-merged\.apk$", "" -replace "\.apk$", ""
    Write-Host "Using existing merged APK: $mergedApkPath" -ForegroundColor Green
} elseif ($LocalFolder) {
    if (-not (Test-Path $LocalFolder)) { Write-Error "Folder '$LocalFolder' not found."; exit 1 }
    $targetFolder = $LocalFolder
    $packageName = Split-Path $LocalFolder -Leaf
    Write-Host "Using local folder: $targetFolder" -ForegroundColor Green
} else {
    if (-not $ResolvedAdb) { Write-Error "adb not found."; exit 1 }
    Write-Host "Checking connected devices..." -ForegroundColor Cyan
    $devicesRaw = & $ResolvedAdb devices
    $devices = $devicesRaw | Select-Object -Skip 1 | Where-Object { $_ -match "\w+\s+device" }
    if (-not $devices) { Write-Error "No devices connected."; exit 1 }
    $deviceList = @(); foreach ($line in $devices) { if ($line -match "^(\S+)\s+device") { $deviceList += $matches[1] } }
    if ($DeviceId) { $Global:AdbArgsPrefix = @("-s", $DeviceId) }
    elseif ($deviceList.Count -gt 1) { 
        for ($i=0; $i -lt $deviceList.Count; $i++) { Write-Host "[$i] $($deviceList[$i])" }
        $selection = Read-Host "Select device"
        $Global:AdbArgsPrefix = @("-s", $deviceList[$selection])
    } else { $Global:AdbArgsPrefix = @("-s", $deviceList[0]) }

    $packagesRaw = & $Global:AdbCommand $Global:AdbArgsPrefix shell pm list packages
    $packages = $packagesRaw | ForEach-Object { $_ -replace "^package:", "" } | Sort-Object
    
    $action = Read-Host "Do you want to (L)ist all packages or (S)earch? [L/S]"
    if ($action -eq 'S') {
        $filter = Read-Host "Enter search term"
        $packages | Where-Object { $_ -like "*$filter*" } | Write-Host
    } else {
        $packages | Write-Host
    }

    $packageName = Read-Host "`nEnter the exact package name"
    if (-not $packageName) { exit 1 }

    $pathsRaw = & $Global:AdbCommand $Global:AdbArgsPrefix shell pm path $packageName
    $targetFolder = Join-Path $PWD $packageName
    if (-not (Test-Path $targetFolder)) { New-Item -ItemType Directory -Path $targetFolder | Out-Null }
    foreach ($line in $pathsRaw) {
        $remotePath = $line -replace "^package:", ""
        & $Global:AdbCommand $Global:AdbArgsPrefix pull $remotePath "$targetFolder\$(Split-Path $remotePath -Leaf)"
    }
}

# --- 1. Merge ---
if ($shouldMerge) {
    $mergedApkPath = Join-Path $PWD "$packageName-merged.apk"
    if (Test-Path $ApkEditorPath) {
        Write-Host "`nMerging APKs using APKEditor..." -ForegroundColor Cyan
        & java -jar $ApkEditorPath m -i $targetFolder -o $mergedApkPath
    } else { Write-Error "APKEditor.jar not found."; exit 1 }
}

# --- 2. Decompile ---
if ($shouldDecompile) {
    $decompiledPath = Join-Path $PWD "$packageName-decompiled"
    if (Test-Path $ApkToolPath) {
        Write-Host "`nDecompiling using Apktool..." -ForegroundColor Cyan
        & java -jar $ApkToolPath d -f -o $decompiledPath $mergedApkPath
    } else { Write-Error "apktool.jar not found."; exit 1 }
}

# --- 3. Inject Network Security Config ---
if ($decompiledPath) {
    Write-Host "`nInjecting Network Security Config..." -ForegroundColor Cyan
    $resDirPath = Join-Path $decompiledPath "res"
    if (-not (Test-Path $resDirPath)) {
        $foundRes = Get-ChildItem -Path $decompiledPath -Filter "res" -Recurse -Directory | Select-Object -First 1
        if ($foundRes) { $resDirPath = $foundRes.FullName } else { $resDirPath = $null }
    }
    
    if ($resDirPath) {
        $xmlDir = Join-Path $resDirPath "xml"
        if (-not (Test-Path $xmlDir)) { New-Item -ItemType Directory -Path $xmlDir -Force | Out-Null }
        $xmlFile = Join-Path $xmlDir "network_security_config.xml"
        $xmlContent = '<?xml version="1.0" encoding="utf-8"?><network-security-config><base-config><trust-anchors><certificates src="system" /><certificates src="user" overridePins="true" /></trust-anchors></base-config></network-security-config>'
        Set-Content -Path $xmlFile -Value $xmlContent -Encoding UTF8
        Write-Host "Created: $xmlFile" -ForegroundColor Green
    }

    $manifestPath = Join-Path $decompiledPath "AndroidManifest.xml"
    if (Test-Path $manifestPath) {
        [xml]$manifestXml = Get-Content $manifestPath
        $nsManager = New-Object System.Xml.XmlNamespaceManager($manifestXml.NameTable)
        $nsManager.AddNamespace("android", "http://schemas.android.com/apk/res/android")
        $appNode = $manifestXml.SelectSingleNode("//application")
        if ($appNode -and -not $appNode.Attributes["android:networkSecurityConfig"]) {
            $appNode.SetAttribute("networkSecurityConfig", "http://schemas.android.com/apk/res/android", "@xml/network_security_config")
            $manifestXml.Save($manifestPath)
            Write-Host "Updated AndroidManifest.xml" -ForegroundColor Green
        }
    }
    
    # --- Remove License Check ---
    if (Test-Path $manifestPath) {
        Write-Host "Checking for com.pairip.licensecheck components..." -ForegroundColor Cyan
        [xml]$manifestXml = Get-Content $manifestPath
        $nsManager = New-Object System.Xml.XmlNamespaceManager($manifestXml.NameTable)
        $nsManager.AddNamespace("android", "http://schemas.android.com/apk/res/android")
        
        # Find any component with 'com.pairip.licensecheck' in its name
        $licenseNodes = $manifestXml.SelectNodes("//*[contains(@android:name, 'com.pairip.licensecheck')]", $nsManager)
        
        # Find any permission with 'CHECK_LICENSE' in its name
        $permissionNodes = $manifestXml.SelectNodes("//uses-permission[contains(@android:name, 'CHECK_LICENSE')]", $nsManager)
        
        $totalRemoved = 0
        if ($licenseNodes.Count -gt 0) {
            foreach ($node in $licenseNodes) {
                Write-Host "Removing component: $($node.Attributes['android:name'].Value)" -ForegroundColor Yellow
                $node.ParentNode.RemoveChild($node) | Out-Null
                $totalRemoved++
            }
        }
        if ($permissionNodes.Count -gt 0) {
            foreach ($node in $permissionNodes) {
                Write-Host "Removing permission: $($node.Attributes['android:name'].Value)" -ForegroundColor Yellow
                $node.ParentNode.RemoveChild($node) | Out-Null
                $totalRemoved++
            }
        }
        
        if ($totalRemoved -gt 0) {
            $manifestXml.Save($manifestPath)
            Write-Host "Removed $totalRemoved license check elements." -ForegroundColor Green
        } else {
            Write-Host "No license check elements found."
        }
    }
}

# --- 4. Build and Sign ---
if ($decompiledPath) {
    Write-Host "`nBuilding and Signing APK..." -ForegroundColor Cyan
    $rebuiltApk = Join-Path $PWD "$packageName-rebuilt.apk"
    if (Test-Path $ApkToolPath) {
        Write-Host "Building APK..."
        & java -jar $ApkToolPath b -f -o $rebuiltApk $decompiledPath
        
        Write-Host "Checking for signer at: $UberApkSignerPath"
        if (Test-Path $UberApkSignerPath) {
            if (Test-Path $rebuiltApk) {
                Write-Host "Signing APK..." -ForegroundColor Cyan
                & java -jar $UberApkSignerPath -a $rebuiltApk --overwrite --debug
                Write-Host "Signed APK: $rebuiltApk" -ForegroundColor Green
            } else {
                Write-Error "Rebuilt APK not found: $rebuiltApk"
            }
        } else {
            Write-Warning "Signer not found at: $UberApkSignerPath"
        }
    }
}
Write-Host "`nDone!" -ForegroundColor Cyan