param(
    [string]$IpaPath = ""
)

$root = $PSScriptRoot
$clang = "C:\Program Files\LLVM\bin\clang++.exe"
$sdk = "$root\toolchain\sdks\iPhoneOS16.5.sdk"
$inc = "$root\toolchain\include"
$tbd = "$root\toolchain\lib\CydiaSubstrate.tbd"

& $clang `
  -target arm64-apple-ios14.0 `
  -isysroot $sdk `
  -I $inc `
  -I "$root\src" `
  -fobjc-arc `
  -std=c++17 `
  -O2 `
  -dynamiclib `
  -fuse-ld=lld `
  -install_name "@executable_path/Frameworks/ModMenu.dylib" `
  -framework UIKit `
  -framework Foundation `
  -framework CoreGraphics `
  -x objective-c++ `
  "$root\src\Tweak.mm" `
  "$root\src\hooks\Hooks.mm" `
  "$root\src\menu\OverrideMenu.mm" `
  "$root\src\ui\ModMenuView.mm" `
  -x none `
  $tbd `
  -o "$root\ModMenu.dylib"

if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

if ($IpaPath -ne "") {
    python "$root\inject.py" $IpaPath
}
