# Builds the C++/WinRT shell: build-shell.ps1 -LibDir <dir with horizon_xbox.lib> [-NativeLibs "a.lib;b.lib"]
param([Parameter(Mandatory)][string]$LibDir, [string]$NativeLibs = '')
$msbuild = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
Write-Host "MSBuild: $msbuild"

# Retarget the project to the SDK version actually installed on the runner (avoids MSB8036)
$sdkRoot = "${env:ProgramFiles(x86)}\Windows Kits\10"
$installed = Get-ChildItem -Path "$sdkRoot\Include" -Directory | Sort-Object Name -Descending | Select-Object -First 1
if ($installed) {
  $sdkVer = $installed.Name
  Write-Host "Retargeting HorizonXbox.vcxproj to Windows SDK $sdkVer"
  # Use PowerShell's XML parsing to safely modify the project file
  [xml]$vcxproj = Get-Content packaging/xbox/HorizonXbox.vcxproj
  $ns = New-Object System.Xml.XmlNamespaceManager $vcxproj.NameTable
  $ns.AddNamespace("msb", "http://schemas.microsoft.com/developer/msbuild/2003")
  $verNode = $vcxproj.SelectSingleNode("//msb:WindowsTargetPlatformVersion", $ns)
  if ($verNode) {
    $verNode.InnerText = $sdkVer
    Write-Host "Updated WindowsTargetPlatformVersion to $sdkVer"
  }
  $vcxproj.Save("packaging/xbox/HorizonXbox.vcxproj")
}

nuget restore packaging/xbox/packages.config -PackagesDirectory packaging/xbox/packages

# Import libraries that crates ship themselves (e.g. windows.0.52.0.lib of windows_x86_64_msvc) are not on
# the linker's path: look them up in the cargo registry and the vendored sources.
$extra = @()
foreach ($lib in ($NativeLibs -split ';' | Where-Object { $_ -like 'windows.*.lib' })) {
  $roots = @("$env:USERPROFILE\.cargo\registry\src", "$PWD\third_party")
  foreach ($root in $roots) {
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem -Path $root -Recurse -Filter $lib -ErrorAction SilentlyContinue |
      Where-Object { $_.FullName -match 'x86_64_msvc' } | ForEach-Object { $extra += $_.DirectoryName }
  }
}
$extra = $extra | Select-Object -Unique
Write-Host "extra lib dirs: $($extra -join ' | ')"

# Environment variables become MSBuild properties without any ';' parsing of a command line.
$env:RustNativeLibs = $NativeLibs
$env:RustExtraLibDirs = ($extra -join ';')
& $msbuild packaging/xbox/HorizonXbox.vcxproj /p:Configuration=Release /p:Platform=x64 "/p:RustLibDir=$LibDir" /p:CppWinRTVerbosity=high /m /nologo /verbosity:normal
$code = $LASTEXITCODE
$gen = 'packaging/xbox/obj/Release/Generated Files'
if (Test-Path $gen) {
  Write-Host '=== Generated Files (top level) ==='
  Get-ChildItem -File $gen | ForEach-Object { Write-Host $_.Name }
  Write-Host '=== Generated Files (recursive .cpp/.h) ==='
  Get-ChildItem -Recurse -File $gen -Include *.cpp,*.h | ForEach-Object { Write-Host $_.FullName }
  foreach ($f in @("$gen\App.g.cpp", "$gen\App.g.h", "$gen\module.g.cpp", "$gen\sources\App.h", "$gen\sources\App.cpp")) {
    if (Test-Path $f) { Write-Host "=== DUMP $f ==="; Get-Content $f -TotalCount 120 | ForEach-Object { Write-Host $_ } }
  }
}
if ($code -ne 0) { exit $code }
if (-not (Test-Path packaging/xbox/out/Release/HorizonXbox.exe)) { throw 'HorizonXbox.exe missing' }
