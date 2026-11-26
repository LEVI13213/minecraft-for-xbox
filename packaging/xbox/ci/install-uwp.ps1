# Installs the Visual Studio UWP C++ components, but only when the runner image lacks them.
$vsw = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vsw -latest -products * -property installationPath
Write-Host "Visual Studio: $vs"
$have = & $vsw -latest -products * -requires Microsoft.VisualStudio.ComponentGroup.UWP.VC.BuildTools -property installationPath
$sdk = Test-Path "${env:ProgramFiles(x86)}\Windows Kits\10\Include\10.0.22621.0\um"
Write-Host "UWP VC build tools present: $([bool]$have); Windows SDK 22621 present: $sdk"
if ($have -and $sdk) { Write-Host 'Nothing to install.'; exit 0 }
$installer = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vs_installer.exe"
$args = @(
  'modify', '--installPath', "`"$vs`"", '--quiet', '--norestart', '--noUpdateInstaller',
  '--add', 'Microsoft.VisualStudio.ComponentGroup.UWP.VC.BuildTools',
  '--add', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
  '--add', 'Microsoft.VisualStudio.Component.Windows11SDK.22621'
)
$p = Start-Process -FilePath $installer -ArgumentList $args -Wait -PassThru -NoNewWindow
Write-Host "vs_installer exit code: $($p.ExitCode)"
# 3010 = installed, reboot suggested; not needed here.
if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { exit $p.ExitCode }
