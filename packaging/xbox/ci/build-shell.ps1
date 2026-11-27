# Builds the C++/WinRT shell: build-shell.ps1 -LibDir <dir with horizon_xbox.lib> [-NativeLibs "a.lib;b.lib"]
param([Parameter(Mandatory)][string]$LibDir, [string]$NativeLibs = '')
$msbuild = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
Write-Host "MSBuild: $msbuild"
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
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if (-not (Test-Path packaging/xbox/out/Release/HorizonXbox.exe)) { throw 'HorizonXbox.exe missing' }
