# ---------------------------------------------------------------
#  build_release.ps1  -  make a signed, production APK of my_player
#  Run it INSIDE the my_player folder:
#     powershell -ExecutionPolicy Bypass -File .\build_release.ps1
#  Safe to run again: an existing key is reused, backups go to .\setup_backup
# ---------------------------------------------------------------
$ErrorActionPreference = 'Stop'

if (-not (Test-Path 'android\app')) {
    Write-Host 'ERROR: run this inside your my_player project folder.' -ForegroundColor Red
    exit 1
}
New-Item -ItemType Directory -Force -Path 'setup_backup' | Out-Null

# ---- 1) signing key (created once, then reused) ----
$jks   = 'android\app\upload-keystore.jks'
$props = 'android\key.properties'

if (-not (Test-Path $jks)) {
    $keytool = (Get-Command keytool -ErrorAction SilentlyContinue).Source
    if (-not $keytool) {
        foreach ($c in @(
            "$env:JAVA_HOME\bin\keytool.exe",
            "$env:ProgramFiles\Android\Android Studio\jbr\bin\keytool.exe",
            "$env:ProgramFiles\Android\Android Studio\jre\bin\keytool.exe")) {
            if ($c -and (Test-Path $c)) { $keytool = $c; break }
        }
    }
    if (-not $keytool) {
        Write-Host 'ERROR: keytool not found. Install Android Studio or a JDK, or add keytool to PATH.' -ForegroundColor Red
        exit 1
    }
    Write-Host 'Creating your signing key. Choose a password and REMEMBER it.' -ForegroundColor Cyan
    $pw1 = Read-Host 'Key password (min 6 characters)' -AsSecureString
    $pw  = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto(
              [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw1))
    if ($pw.Length -lt 6) { Write-Host 'Password too short.' -ForegroundColor Red; exit 1 }
    & $keytool -genkeypair -v -keystore $jks -alias upload -keyalg RSA -keysize 2048 `
        -validity 10000 -storepass $pw -keypass $pw -dname 'CN=my_player, O=my_player, C=BD'
    if ($LASTEXITCODE -ne 0) { Write-Host 'keytool failed.' -ForegroundColor Red; exit 1 }
    $lines = @(
        "storePassword=$pw",
        "keyPassword=$pw",
        'keyAlias=upload',
        'storeFile=upload-keystore.jks'
    )
    [System.IO.File]::WriteAllText((Join-Path (Get-Location) $props), ($lines -join "`n") + "`n")
    Write-Host 'Key created: android\app\upload-keystore.jks  (BACK THIS FILE UP + remember the password)' -ForegroundColor Yellow
} else {
    Write-Host 'Using existing signing key.'
    if (-not (Test-Path $props)) {
        Write-Host 'ERROR: android\key.properties is missing for the existing key.' -ForegroundColor Red
        exit 1
    }
}

# keep secrets out of git
$gi = 'android\.gitignore'
if (Test-Path $gi) {
    $g = Get-Content $gi -Raw
    foreach ($x in @('key.properties', '*.jks')) {
        if ($g -notmatch [regex]::Escape($x)) { Add-Content $gi $x }
    }
}

# ---- 2) tell Gradle to sign release builds with that key ----
$gradle = 'android\app\build.gradle.kts'
if (Test-Path $gradle) {
    Copy-Item $gradle 'setup_backup\build.gradle.kts.bak' -Force
    $g = [System.IO.File]::ReadAllText((Resolve-Path $gradle).Path)
    if ($g -match 'getByName\("release"\)' -and $g -match 'keystoreProperties') {
        Write-Host 'Gradle signing already set up.'
    } else {
        $load = @'
val keystoreProperties = java.util.Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(java.io.FileInputStream(keystorePropertiesFile))
}

'@
        $sign = @'
    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = file(keystoreProperties["storeFile"] as String)
            storePassword = keystoreProperties["storePassword"] as String
        }
    }

'@
        $okA = $g -match '(?m)^android \{'
        $okB = $g -match '(?m)^\s*buildTypes \{'
        $okC = $g -match 'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)'
        if ($okA -and $okB -and $okC) {
            $g = [regex]::Replace($g, '(?m)^android \{', { param($m) $load + 'android {' }, 1)
            $g = [regex]::Replace($g, '(?m)^(\s*)buildTypes \{', { param($m) $sign + $m.Groups[1].Value + 'buildTypes {' }, 1)
            $g = $g -replace 'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)', 'signingConfig = signingConfigs.getByName("release")'
            [System.IO.File]::WriteAllText((Resolve-Path $gradle).Path, $g)
            Write-Host 'Gradle: release signing added.' -ForegroundColor Green
        } else {
            Write-Host 'Could not patch build.gradle.kts automatically (it differs from the standard template).' -ForegroundColor Yellow
            Write-Host 'Send me that file and I will patch it. You can still build below, but it will be signed with the DEBUG key.' -ForegroundColor Yellow
        }
    }
} else {
    Write-Host 'No android\app\build.gradle.kts found (Groovy project?).' -ForegroundColor Yellow
    Write-Host 'Send me android\app\build.gradle and I will give you the exact signing edit.' -ForegroundColor Yellow
}

# ---- 3) build ----
Write-Host ''
Write-Host 'Building release APK (this takes a few minutes)...' -ForegroundColor Cyan
flutter pub get
flutter build apk --release --split-per-abi
if ($LASTEXITCODE -ne 0) { Write-Host 'Build FAILED - send me the last 30 lines above.' -ForegroundColor Red; exit 1 }
flutter build appbundle --release
if ($LASTEXITCODE -ne 0) { Write-Host 'App bundle build FAILED - send me the last 30 lines above.' -ForegroundColor Red; exit 1 }

Write-Host ''
Write-Host 'DONE. Your APKs:' -ForegroundColor Green
Get-ChildItem 'build\app\outputs\flutter-apk\*-release.apk' | ForEach-Object {
    '{0}  ({1:N1} MB)' -f $_.FullName, ($_.Length / 1MB)
}
Write-Host 'Most phones: use app-arm64-v8a-release.apk' -ForegroundColor Cyan
if (Test-Path 'build\app\outputs\bundle\release\app-release.aab') {
    Write-Host 'Google Play upload file: build\app\outputs\bundle\release\app-release.aab' -ForegroundColor Cyan
}
