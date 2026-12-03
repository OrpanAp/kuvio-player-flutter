# ---------------------------------------------------------------
#  apply_branding.ps1  -  turns "my_player" into "Kuvio"
#    * app name  -> Kuvio
#    * app id    -> app.kuvio.player   (was com.example.my_player)
#    * new launcher icon (round, adaptive, themed) + notification icon
#  Put this file and the "branding" folder in your my_player project
#  folder (next to pubspec.yaml), then run:
#     powershell -ExecutionPolicy Bypass -File .\apply_branding.ps1
#  Backups of every file it changes go to .\setup_backup\branding
#  Edit the two lines below first if you want a different name / id.
# ---------------------------------------------------------------
$AppName = 'Kuvio'
$NewId   = 'app.kuvio.player'     # lowercase letters, digits, dots only
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path 'android\app\src\main') -or -not (Test-Path 'pubspec.yaml')) {
    Write-Host 'ERROR: run this inside your my_player project folder.' -ForegroundColor Red; exit 1
}
if (-not (Test-Path 'branding\res')) {
    Write-Host 'ERROR: the "branding" folder is missing next to this script.' -ForegroundColor Red; exit 1
}
if ($NewId -notmatch '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$') {
    Write-Host 'ERROR: $NewId must look like app.kuvio.player' -ForegroundColor Red; exit 1
}
$bk = 'setup_backup\branding'
New-Item -ItemType Directory -Force -Path $bk | Out-Null
function Backup($p) { if (Test-Path $p) { Copy-Item $p (Join-Path $bk (($p -replace '[\\/:]', '_'))) -Force } }

# ---- 1) icons ----
$res = 'android\app\src\main\res'
Copy-Item 'branding\res\*' $res -Recurse -Force
Write-Host 'icons: installed' -ForegroundColor Green

# ---- 2) app name in the manifest ----
$man = 'android\app\src\main\AndroidManifest.xml'
Backup $man
$x = [System.IO.File]::ReadAllText((Resolve-Path $man).Path)
if ($x -match 'android:label="[^"]*"') {
    $x = [regex]::Replace($x, 'android:label="[^"]*"', ('android:label="' + $AppName + '"'), 1)
    [System.IO.File]::WriteAllText((Resolve-Path $man).Path, $x, $utf8)
    Write-Host "app name: $AppName" -ForegroundColor Green
} else {
    Write-Host 'WARNING: no android:label found in AndroidManifest.xml - set it by hand.' -ForegroundColor Yellow
}

# ---- 3) application id (Gradle) ----
$gradle = @('android\app\build.gradle.kts', 'android\app\build.gradle') | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($gradle) {
    Backup $gradle
    $g = [System.IO.File]::ReadAllText((Resolve-Path $gradle).Path)
    $g = [regex]::Replace($g, '(namespace|applicationId)(\s*=\s*|\s+)"[^"]*"', ('${1}${2}"' + $NewId + '"'))
    [System.IO.File]::WriteAllText((Resolve-Path $gradle).Path, $g, $utf8)
    Write-Host "app id: $NewId" -ForegroundColor Green
} else {
    Write-Host 'WARNING: no android\app\build.gradle(.kts) found.' -ForegroundColor Yellow
}

# ---- 4) MainActivity.kt: new package + folder ----
$kroot = 'android\app\src\main\kotlin'
$kt = Get-ChildItem $kroot -Recurse -Filter 'MainActivity.kt' | Select-Object -First 1
if ($kt) {
    Backup $kt.FullName
    $k = [System.IO.File]::ReadAllText($kt.FullName)
    $k = [regex]::Replace($k, '(?m)^package\s+[\w\.]+', ('package ' + $NewId), 1)
    $k = $k.Replace('com.example.my_player.PIP_ACTION', ($NewId + '.PIP_ACTION'))
    $newDir = Join-Path $kroot ($NewId -replace '\.', '\')
    New-Item -ItemType Directory -Force -Path $newDir | Out-Null
    $newFile = Join-Path (Resolve-Path $newDir).Path 'MainActivity.kt'
    [System.IO.File]::WriteAllText($newFile, $k, $utf8)
    if ($kt.FullName -ne $newFile) {
        Remove-Item $kt.FullName -Force
        $d = $kt.Directory
        while ($d.FullName.TrimEnd('\') -ne (Resolve-Path $kroot).Path.TrimEnd('\') -and
               @(Get-ChildItem $d.FullName -Force).Count -eq 0) {
            $parent = $d.Parent; Remove-Item $d.FullName -Force; $d = $parent
        }
    }
    Write-Host 'MainActivity.kt: moved to the new package' -ForegroundColor Green
} else {
    Write-Host 'WARNING: MainActivity.kt not found - run setup_android.ps1 / copy it first.' -ForegroundColor Yellow
}

# ---- 5) Dart: notification channel, notification icon, visible name ----
$dm = 'lib\main.dart'
if (Test-Path $dm) {
    Backup $dm
    $t = [System.IO.File]::ReadAllText((Resolve-Path $dm).Path)
    $t = $t.Replace('com.example.my_player.playback', ($NewId + '.playback'))
    if ($t -notmatch 'androidNotificationIcon') {
        $t = [regex]::Replace($t, 'androidNotificationOngoing:\s*true,',
            ("androidNotificationOngoing: true,`r`n          androidNotificationIcon: 'drawable/ic_stat_kuvio',"), 1)
    }
    [System.IO.File]::WriteAllText((Resolve-Path $dm).Path, $t, $utf8)
}
Get-ChildItem 'lib' -Filter '*.dart' -Recurse | ForEach-Object {
    $s = [System.IO.File]::ReadAllText($_.FullName)
    if ($s.Contains("'My Player'")) {
        Backup $_.FullName
        [System.IO.File]::WriteAllText($_.FullName, $s.Replace("'My Player'", ("'" + $AppName + "'")), $utf8)
    }
}
Write-Host 'Dart: updated' -ForegroundColor Green

# ---- 6) anything still using the old id? ----
$left = Get-ChildItem 'android\app\src', 'lib' -Recurse -File -ErrorAction SilentlyContinue |
    Select-String -Pattern 'com.example.my_player' -SimpleMatch
if ($left) {
    Write-Host 'Still mentions the old id (check these):' -ForegroundColor Yellow
    $left | ForEach-Object { '  ' + $_.Path + ':' + $_.LineNumber }
} else {
    Write-Host 'No leftovers of the old id.' -ForegroundColor Green
}

Write-Host ''
Write-Host 'Cleaning the old build...' -ForegroundColor Cyan
flutter clean
flutter pub get
Write-Host ''
Write-Host "DONE. Next:  .\build_release.ps1   (makes the signed $AppName APK + Play Store bundle)" -ForegroundColor Green
Write-Host 'NOTE: the new id installs as a NEW app next to the old my_player; uninstall the old one.' -ForegroundColor Yellow
