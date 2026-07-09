param(
  [Parameter(Mandatory = $true)][string]$MsixPath,
  [switch]$Launch
)

$ErrorActionPreference = 'Stop'
$LogPrefix = '[codex-msix-install]'

function Write-Log {
  param([string]$Message)
  Write-Host "$LogPrefix $Message"
}

function Fail {
  param([string]$Message)
  throw "$LogPrefix error: $Message"
}

function Test-IsAdministrator {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = [Security.Principal.WindowsPrincipal]::new($identity)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Stop-CodexDesktopProcesses {
  $processes = Get-Process -Name 'Codex' -ErrorAction SilentlyContinue | Where-Object {
    $_.Path -and $_.Path -like '*\WindowsApps\OpenAI.Codex_*\app\Codex.exe'
  }
  foreach ($process in $processes) {
    Write-Log "stopping Codex desktop process pid=$($process.Id)"
    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
  }
}

if (-not (Test-IsAdministrator)) {
  Fail 'installing a self-signed MSIX requires an elevated PowerShell so the signer can be trusted in LocalMachine certificate stores'
}

$resolvedMsix = Resolve-Path -LiteralPath $MsixPath -ErrorAction Stop
$msix = $resolvedMsix.ProviderPath
$signature = Get-AuthenticodeSignature -LiteralPath $msix
if (-not $signature.SignerCertificate) {
  Fail "MSIX is not signed or the signer certificate could not be read: $msix"
}

$cert = $signature.SignerCertificate
$tempCert = Join-Path $env:TEMP ('codex-msix-signing-' + $cert.Thumbprint + '.cer')
try {
  Export-Certificate -Cert $cert -FilePath $tempCert -Force | Out-Null
  Import-Certificate -FilePath $tempCert -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
  Import-Certificate -FilePath $tempCert -CertStoreLocation Cert:\LocalMachine\TrustedPeople | Out-Null
  Import-Certificate -FilePath $tempCert -CertStoreLocation Cert:\CurrentUser\Root | Out-Null
  Import-Certificate -FilePath $tempCert -CertStoreLocation Cert:\CurrentUser\TrustedPeople | Out-Null
} finally {
  Remove-Item -LiteralPath $tempCert -Force -ErrorAction SilentlyContinue
}
Write-Log "trusted signer certificate: $($cert.Thumbprint)"

$existing = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($existing) {
  Stop-CodexDesktopProcesses
  Write-Log "removing existing package: $($existing.PackageFullName)"
  try {
    Remove-AppxPackage -Package $existing.PackageFullName -PreserveApplicationData -ErrorAction Stop
  } catch {
    Write-Log 'PreserveApplicationData is not supported here; retrying normal Remove-AppxPackage'
    Remove-AppxPackage -Package $existing.PackageFullName -ErrorAction Stop
  }
}

Write-Log "installing patched MSIX: $msix"
Add-AppxPackage -Path $msix -ErrorAction Stop
$installed = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction Stop | Select-Object -First 1
Write-Log "installed package: $($installed.PackageFullName)"
Write-Log "signature: $($installed.SignatureKind)"

if ($Launch) {
  $manifest = Get-AppxPackageManifest -Package $installed.PackageFullName
  $appId = ($manifest.Package.Applications.Application | Select-Object -First 1).Id
  $activationId = "shell:AppsFolder\$($installed.PackageFamilyName)!$appId"
  Write-Log "launching Codex via app activation: $activationId"
  Start-Process -FilePath 'explorer.exe' -ArgumentList $activationId
}
