# Builds the C++/WinRT shell: build-shell.ps1 -LibDir <dir with horizon_xbox.lib> [-NativeLibs "a.lib;b.lib"]
param([Parameter(Mandatory)][string]$LibDir, [string]$NativeLibs = '')
$msbuild = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
Write-Host "MSBuild: $msbuild"
nuget restore packaging/xbox/packages.config -PackagesDirectory packaging/xbox/packages
$args = @('packaging/xbox/HorizonXbox.vcxproj', '/p:Configuration=Release', '/p:Platform=x64',
          "/p:RustLibDir=$LibDir", '/m', '/nologo', '/verbosity:minimal')
# ';' separates MSBuild properties: escape it inside the list.
if ($NativeLibs) { $args += "/p:RustNativeLibs=$($NativeLibs -replace ';', '%3B')" }
& $msbuild @args
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if (-not (Test-Path packaging/xbox/out/Release/HorizonXbox.exe)) { throw 'HorizonXbox.exe missing' }
