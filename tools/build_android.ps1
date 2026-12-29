#requires -Version 5.1
<#
Use an isolated ASCII-only working path for Android Gradle.
No signing file or personal recording is copied into the source or output.
#>
[CmdletBinding()]
param(
    [string]$SdkRoot = (Join-Path $env:LOCALAPPDATA 'JingshiDev'),
    [string]$SigningDirectory = $env:JINGSHI_SIGNING_DIR,
    [switch]$DebugPackage
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$inputTree = (Resolve-Path (Join-Path $root 'clients')).Path
if ($SdkRoot -match '[^\x00-\x7F]') { throw "Use an ASCII-only SDK/staging path for Gradle." }
$SdkRoot = (Resolve-Path -LiteralPath $SdkRoot).Path
$stage = Join-Path $SdkRoot ('staging\' + [guid]::NewGuid().ToString('N'))
if (!$SigningDirectory) { $SigningDirectory = Join-Path $SdkRoot 'signing' }
if (!$DebugPackage) {
    foreach ($file in @('key.pass','jingshi.p12')) {
        if (!(Test-Path -LiteralPath (Join-Path $SigningDirectory $file) -PathType Leaf)) {
            throw 'Local production key is not available. For an independent QA build specify -DebugPackage.'
        }
    }
}
$flutter = Join-Path $SdkRoot 'flutter\bin\flutter.bat'
$tools = Join-Path $SdkRoot 'android\build-tools\37.0.0'
if (!(Test-Path -LiteralPath $flutter)) { throw 'Install Flutter in the selected SDK directory first.' }
$settings = @{
    FLUTTER_ROOT=(Join-Path $SdkRoot 'flutter')
    ANDROID_HOME=(Join-Path $SdkRoot 'android')
    ANDROID_SDK_ROOT=(Join-Path $SdkRoot 'android')
    ANDROID_USER_HOME=(Join-Path $SdkRoot 'android-user')
    ANDROID_AVD_HOME=(Join-Path $SdkRoot 'android-user\avd')
    PUB_CACHE=(Join-Path $SdkRoot 'pub-cache')
    GRADLE_USER_HOME=(Join-Path $SdkRoot 'gradle')
    JAVA_TOOL_OPTIONS='-Dfile.encoding=UTF-8'
    JINGSHI_BENCH=$null
    JINGSHI_SIGNING_DIR=$(if (!$DebugPackage) { (Resolve-Path $SigningDirectory).Path })
    FLUTTER_SUPPRESS_ANALYTICS='true'
    DART_SUPPRESS_ANALYTICS='true'
    CI='true'
}
$previous = @{}
foreach ($name in $settings.Keys) {
    $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    [Environment]::SetEnvironmentVariable($name, $settings[$name], 'Process')
}
function Invoke-CheckedBuildStep {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Build step $Program returned $LASTEXITCODE" }
}
Push-Location -LiteralPath $inputTree
try {
    foreach ($entry in (Get-Content 'ASSETS.sha256' -Encoding UTF8)) {
        if ($entry -match '^([a-fA-F0-9]{64})  (assets/.+)$') {
            $expected = $Matches[1]
            if ((Get-FileHash -LiteralPath $Matches[2] -Algorithm SHA256).Hash -ne $expected) {
                throw "Asset verification failed."
            }
        }
    }
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    foreach ($entry in @('android','lib','assets','pubspec.lock','pubspec.yaml','analysis_options.yaml')) {
        Copy-Item -LiteralPath (Join-Path $inputTree $entry) -Destination $stage -Recurse
    }
    Set-Location -LiteralPath $stage
    Invoke-CheckedBuildStep $flutter @('pub','get','--enforce-lockfile')
    $mode = if ($DebugPackage) { 'debug' } else { 'release' }
    Invoke-CheckedBuildStep $flutter @('build','apk',("--"+$mode),'--target-platform','android-arm64,android-x64','-t','lib/main.dart')
    $apk = Join-Path $stage "build\app\outputs\flutter-apk\app-$mode.apk"
    Invoke-CheckedBuildStep (Join-Path $tools 'apksigner.bat') @('verify','--verbose','--print-certs',$apk)
    Invoke-CheckedBuildStep (Join-Path $tools 'zipalign.exe') @('-c','-P','16','4',$apk)
    $metadata = & (Join-Path $tools 'aapt.exe') dump badging $apk
    $packageName = if ($DebugPackage) { 'app.jingshi.jingshi.qa' } else { 'app.jingshi.jingshi' }
    if ($LASTEXITCODE -ne 0 -or !$metadata[0].Contains("name='$packageName'")) { throw 'Application ID mismatch.' }
    if (!$DebugPackage -and ($metadata -match 'android.permission.INTERNET')) { throw 'Unexpected network permission.' }
    Get-FileHash -LiteralPath $apk -Algorithm SHA256 | Format-List
    Write-Output "Verified artifact: $apk"
} finally {
    Pop-Location
    foreach ($name in $previous.Keys) {
        [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process')
    }
}
