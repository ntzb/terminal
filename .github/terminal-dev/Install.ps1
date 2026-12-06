#Requires -PSEdition Desktop
# Installs Terminal Dev.
#   Install.ps1          From the files next to this script (a build artifact or the release zip).
#                        Works while Terminal Dev is open; the update then applies when it closes.
#   Install.ps1 -Online  From the latest GitHub release, linked to its .appinstaller so Windows keeps
#                        it updated from then on. One time per PC; Terminal Dev must be closed.
# The signing certificate is trusted first if needed (one admin prompt).
param([switch]$Online)
$ErrorActionPreference = 'Stop'
$expectedThumbprint = 'AD8E339FCB71D2A3065AFEE8DC284AA3970C30A0'
$latest = 'https://github.com/ntzb/terminal/releases/latest/download'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-PackageIdentity([string]$Path) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $reader = [IO.StreamReader]::new($zip.GetEntry('AppxManifest.xml').Open())
        try { ([xml]$reader.ReadToEnd()).Package.Identity } finally { $reader.Dispose() }
    } finally {
        $zip.Dispose()
    }
}

function Install-Certificate([string]$Path) {
    $thumbprint = [Security.Cryptography.X509Certificates.X509Certificate2]::new($Path).Thumbprint
    if ($thumbprint -ne $expectedThumbprint) { throw "Unexpected signing certificate $thumbprint in $Path" }
    $trusted = { [bool](Get-ChildItem Cert:\LocalMachine\TrustedPeople | Where-Object Thumbprint -EQ $thumbprint) }
    if (& $trusted) { return }
    Write-Host 'Trusting the signing certificate (admin prompt)...'
    $command = "Import-Certificate -FilePath '$Path' -CertStoreLocation Cert:\LocalMachine\TrustedPeople"
    Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile', '-Command', $command
    if (-not (& $trusted)) { throw 'The certificate was not trusted; the package cannot be installed.' }
}

$installed = Get-AppxPackage WindowsTerminalDev

if ($Online) {
    # -AppInstallerFile can't defer registration, so nothing from the package may be running.
    if ($installed) {
        $location = $installed.InstallLocation.TrimEnd('\') + '\'
        if (Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($location, [StringComparison]::OrdinalIgnoreCase) }) {
            throw 'Terminal Dev is running. Close all its windows, then run this from Win+R > powershell. Only this one-time setup needs it closed.'
        }
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $temp = New-Item -ItemType Directory -Force (Join-Path $env:TEMP 'terminal-dev-online')
    $cer = Join-Path $temp 'terminal-dev.cer'
    $appInstaller = Join-Path $temp 'TerminalDev.appinstaller'
    Invoke-WebRequest "$latest/terminal-dev.cer" -OutFile $cer -UseBasicParsing
    Invoke-WebRequest "$latest/TerminalDev.appinstaller" -OutFile $appInstaller -UseBasicParsing
    Install-Certificate $cer

    Write-Host "Installing Terminal Dev $(([xml](Get-Content -Raw $appInstaller)).AppInstaller.Version) from the latest release..."
    Add-AppxPackage -AppInstallerFile $appInstaller
    $package = Get-AppxPackage WindowsTerminalDev
    $null = [Windows.Management.Deployment.PackageManager, Windows.Management.Deployment, ContentType = WindowsRuntime]
    $winrtPackage = [Windows.Management.Deployment.PackageManager]::new().FindPackagesForUser('', $package.PackageFamilyName) | Select-Object -First 1
    $info = $winrtPackage.GetAppInstallerInfo()
    if ($info) {
        Write-Host "Installed $($package.Version); updates from $($info.Uri.AbsoluteUri)"
    } else {
        Write-Warning "Installed $($package.Version), but it is not linked to the .appinstaller, so it won't update itself."
    }
    return
}

$cer = Join-Path $PSScriptRoot 'terminal-dev.cer'
$msix = Get-ChildItem $PSScriptRoot -Filter 'WindowsTerminalDev_*_x64.msix' |
    Sort-Object { [version](Get-PackageIdentity $_.FullName).Version } | Select-Object -Last 1
if (-not $msix -or -not (Test-Path $cer)) { throw "Expected terminal-dev.cer and WindowsTerminalDev_*_x64.msix next to $PSCommandPath" }
$version = (Get-PackageIdentity $msix.FullName).Version
Install-Certificate $cer

$appxFiles = @(Get-ChildItem (Join-Path $PSScriptRoot 'Dependencies') -Filter *.appx -ErrorAction SilentlyContinue) +
    @(Get-ChildItem $PSScriptRoot -Filter *.appx)
$deps = foreach ($appx in $appxFiles) {
    $id = Get-PackageIdentity $appx.FullName
    $present = Get-AppxPackage -Name $id.Name | Where-Object { "$($_.Architecture)" -eq $id.ProcessorArchitecture -and [version]$_.Version -ge [version]$id.Version }
    if (-not $present) { $appx.FullName }
}

Write-Host "Installing $($msix.Name)..."
$params = @{ Path = $msix.FullName; ForceUpdateFromAnyVersion = $true; DeferRegistrationWhenPackagesAreInUse = $true }
if ($deps) { $params.DependencyPath = @($deps) }
Add-AppxPackage @params
$package = Get-AppxPackage WindowsTerminalDev
if ($package.Version -ne $version) {
    Write-Host "Terminal Dev is open; $version is staged and applies when it closes."
} else {
    Write-Host "Installed $($package.Version)"
}
