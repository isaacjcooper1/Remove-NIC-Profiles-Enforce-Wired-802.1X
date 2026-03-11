<#
SYNOPSIS
    Diagnoses factors that may affect wired (802.1X) LAN profiles and network adapter installation:
    - Presence of Group Policy (GPO) wired policies and dot3svc policy cache
    - Intune/MDM wired policy (WiredNetwork CSP via PolicyManager)
    - Device installation restriction policies from GPO and Intune (PolicyManager)
    - Current netsh wired profiles status for a specified interface

DESCRIPTION
    This script collects signals that commonly block or control wired Ethernet configuration:
      1) Checks for the GPO wired policy registry footprint and dot3svc policy cache files.
      2) Checks for Intune/MDM wired policy via PolicyManager (LanXML presence).
      3) Reads Device Installation Restrictions (GPO) including DenyUnspecified, Deny lists, and class GUIDs.
      4) Heuristically checks PolicyManager for DeviceInstallation CSP presence.
      5) Executes 'netsh lan show profiles' for the target interface to confirm access and list profiles.
    Outputs a PSObject with all findings and formats it for easy reading.

AUTHOR
    Isaac Cooper

DATE
    2025-10-5
#>

[CmdletBinding()]
param(
    [string]$InterfaceName = "Ethernet"
)

function Get-RegistryValue {
    param([string]$Path,[string]$Name)
    try {
        $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop
        return $item.$Name
    } catch { return $null }
}

function Test-PathSafe { param([string]$p) try { Test-Path -Path $p -ErrorAction Stop } catch { $false } }

# 1) Wired policy – GPO footprint
$WiredGpoKey   = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WiredL2\GP_Policy'
$WiredGpoPresent = Test-PathSafe $WiredGpoKey

# Wired policy cache files (dot3svc)
$WiredPolicyCache = @()
if (Test-PathSafe 'C:\Windows\dot3svc\Policies') {
    $WiredPolicyCache = Get-ChildItem -Path 'C:\Windows\dot3svc\Policies' -Filter '*.TMP' -ErrorAction SilentlyContinue
}
$WiredPolicyCachePresent = ($WiredPolicyCache.Count -gt 0)

# 2) Wired policy – Intune (WiredNetwork CSP via Policy CSP/PolicyManager)
# NOTE: PolicyManager is where most CSP-backed settings surface on-device.
$WiredCspKey = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\WiredNetwork'
$WiredCspLanXml = Get-RegistryValue -Path $WiredCspKey -Name 'LanXML'
$WiredCspPresent = [bool]$WiredCspLanXml

# 3) Device Installation Restrictions – GPO
$DevInstGpoKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions'
$DevInstGpoPresent = Test-PathSafe $DevInstGpoKey

# Read common restriction flags/lists
$DenyUnspecified      = Get-RegistryValue -Path $DevInstGpoKey -Name 'DenyUnspecified'
$DenyDeviceIDs        = @()
$DenyDeviceInstanceIDs= @()
$DenyDeviceClasses    = @()

if ($DevInstGpoPresent) {
    foreach ($sub in 'DenyDeviceIDs','DenyDeviceInstanceIDs','DenyDeviceClasses') {
        $subKey = Join-Path $DevInstGpoKey $sub
        if (Test-PathSafe $subKey) {
            $DenyList = (Get-Item $subKey -ErrorAction SilentlyContinue).GetValueNames() | ForEach-Object {
                Get-RegistryValue -Path $subKey -Name $_
            }
            Set-Variable -Name $sub -Value $DenyList
        }
    }
}

# Network adapters class GUID (ClassGuid "Net")
$NetClassGuid = '{4d36e972-e325-11ce-bfc1-08002be10318}'

$BlocksNetworkClass = $false
if ($DenyDeviceClasses) {
    $BlocksNetworkClass = ($DenyDeviceClasses -match [regex]::Escape($NetClassGuid))
}

# 4) Device Installation Restrictions – Intune (Policy CSP area)
# Heuristic check for DeviceInstallation CSP via PolicyManager
$DevInstCspBase = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\DeviceInstallation'
$DevInstCspPresent = Test-PathSafe $DevInstCspBase

# 5) Current wired profiles on the target interface (policy may lock add/delete)
$ProfilesOut = & netsh lan show profiles interface="$InterfaceName" 2>&1 | Out-String
$NetshOk = $LASTEXITCODE -eq 0

# 6) Build diagnosis
$Diagnosis = [pscustomobject]@{
    TimeStamp                        = (Get-Date)
    InterfaceName                    = $InterfaceName
    WiredPolicyGPO_Present           = $WiredGpoPresent -or $WiredPolicyCachePresent
    WiredPolicyGPO_RegKey            = $WiredGpoKey
    WiredPolicyGPO_CacheFiles        = ($WiredPolicyCache | Select-Object -Expand FullName)
    WiredPolicyIntune_Present        = $WiredCspPresent
    WiredPolicyIntune_LanXmlPresent  = $WiredCspPresent
    DeviceInstallGPO_Present         = $DevInstGpoPresent
    DeviceInstallGPO_DenyUnspecified = $DenyUnspecified
    DeviceInstallGPO_BlocksNetClass  = $BlocksNetworkClass
    DeviceInstallGPO_DenyDeviceIDs   = $DenyDeviceIDs
    DeviceInstallGPO_DenyClassGuids  = $DenyDeviceClasses
    DeviceInstallIntune_Present      = $DevInstCspPresent
    NetshProfilesQuerySucceeded      = $NetshOk
    NetshProfilesOutput              = $ProfilesOut.Trim()
}

$Diagnosis | Format-List