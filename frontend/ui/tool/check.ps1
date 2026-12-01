# Runs the checks Claude reads back: pub get, analyze, tests and (with
# -Build) a debug APK build. Output goes to build\checks\*.txt.
#   .\tool\check.ps1            pub get + analyze + tests
#   .\tool\check.ps1 -Build     ...and a debug APK build
param([switch]$Build, [switch]$NoTests)
$ErrorActionPreference = 'Continue'
Set-Location (Split-Path -Parent $PSScriptRoot)
$out = 'build\checks'
New-Item -ItemType Directory -Force $out | Out-Null
Remove-Item "$out\*.txt" -ErrorAction SilentlyContinue
flutter --version *> "$out\version.txt"
Write-Host 'flutter pub get...'
flutter pub get *> "$out\pub_get.txt"
Write-Host 'flutter analyze...'
flutter analyze --no-fatal-infos --no-fatal-warnings *> "$out\analyze.txt"
if (-not $NoTests) {
  Write-Host 'flutter test...'
  flutter test --reporter expanded *> "$out\test.txt"
}
if ($Build) {
  Write-Host 'flutter build apk --debug...'
  flutter build apk --debug *> "$out\build.txt"
}
'done' | Out-File "$out\done.txt"
Write-Host "Done. Results are in $out (Claude can read them)."
