$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path evidence | Out-Null
$system = Get-CimInstance Win32_OperatingSystem
[ordered]@{freeSystemBytes=(Get-PSDrive C).Free;availableMemoryKiB=$system.FreePhysicalMemory;threads=[Environment]::ProcessorCount;admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)} | ConvertTo-Json | Set-Content evidence/capacity.json
Get-Content evidence/capacity.json
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vc = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
$sdk = 'Microsoft.VisualStudio.Component.Windows11SDK.26100'
$vs = @(& $vswhere -products '*' -version '[17.14,17.15)' -requires $vc $sdk -format json | ConvertFrom-Json | ForEach-Object { $_ })
if ($vs.Count -ne 1) { throw 'Expected one VS installation with both components' }
$vs = $vs[0]
$tools = Join-Path $vs.installationPath 'VC\Tools\MSVC\14.44.35207'
$kit = "${env:ProgramFiles(x86)}\Windows Kits\10"
$rust = "$HOME\.rustup\toolchains\1.100.1-x86_64-pc-windows-msvc"
$stable = "$HOME\.rustup\toolchains\stable-x86_64-pc-windows-msvc"
if (!(Test-Path "$rust\bin\rustc.exe")) { $rust = $stable }
$sdkProducts = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { $_.DisplayName -like 'Windows Software Development Kit*' } | Select-Object DisplayName,DisplayVersion)
$files = [ordered]@{}
foreach($file in @("$tools\bin\Hostx64\x64\cl.exe","$tools\bin\Hostx64\x64\link.exe","$tools\bin\Hostx64\x64\lib.exe","$kit\bin\10.0.26100.0\x64\rc.exe","$kit\bin\10.0.26100.0\x64\mt.exe","$kit\Include\10.0.26100.0\um\Windows.h","$kit\Lib\10.0.26100.0\um\x64\kernel32.lib","$kit\Lib\10.0.26100.0\ucrt\x64\ucrt.lib","$rust\bin\rustc.exe","$rust\bin\cargo.exe")) {
 $name = Split-Path $file -Leaf
 if (!(Test-Path -LiteralPath $file -PathType Leaf)) { $files[$name] = $null; continue }
 $record = [ordered]@{sha256=(Get-FileHash $file).Hash;version=(Get-Item $file).VersionInfo.FileVersion}
 if ($name -in 'cl.exe','link.exe','lib.exe','rc.exe','mt.exe') {
   $sig = Get-AuthenticodeSignature $file
   $record.status = [string]$sig.Status
   $record.publisher = $sig.SignerCertificate.Subject
   $record.thumbprint = $sig.SignerCertificate.Thumbprint
 }
 $files[$name] = $record
}
$report = [ordered]@{image=$env:ImageVersion;os=$env:ImageOS;product=$vs.productId;vs=$vs.installationVersion;components=@($vc,$sdk);sdk=$sdkProducts;files=$files}
$report | ConvertTo-Json -Depth 6 | Set-Content evidence/toolchain.json -Encoding utf8NoBOM
Get-Content evidence/toolchain.json
if ($env:MODE -eq 'inventory') { exit 0 }
if ($vs.installationVersion -ne '17.14.38010.16' -or !$vs.isComplete -or !$vs.isLaunchable) {throw 'Unapproved VS installation'}
if ('10.1.26100.9457' -notin $sdkProducts.DisplayVersion) { throw 'SDK servicing pin missing' }
foreach ($key in $files.Keys) {
 if (!$files[$key]) {throw "Missing $key"}
 if ($key -in 'cl.exe','link.exe','lib.exe','rc.exe','mt.exe' -and ($files[$key].status -ne 'Valid' -or $files[$key].publisher -notmatch '^CN=Microsoft Corporation,')) {throw "Signature failure for $key"}
}
if ($files['rustc.exe'].sha256 -ne 'f541bdcfb8aa8d620aaefd9d61ef2766261e8aac163f63e210935093d72f92d2' -or $files['cargo.exe'].sha256 -ne '2f6ad610878d6bfcb3440ec9164f4260a009527446dde776917dd5d15ce01786') {throw 'Rust binary pin mismatch'}
# No approval via a dispatch parameter. Requires a reviewed change after builder admission.
$acceptedInventory = 'UNQUALIFIED'
if ((Get-FileHash evidence/toolchain.json).Hash -ne $acceptedInventory) {throw 'Builder is on hold'}
"VSROOT=$($vs.installationPath)" >> $env:GITHUB_ENV
"RUSTBIN=$rust\bin" >> $env:GITHUB_ENV
