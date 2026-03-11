<#
SYNOPSIS
    Resets TCP/IP interface registry keys, deploys a wired LAN (802.1X) profile via netsh,
    and restarts Wired AutoConfig (dot3svc).

DESCRIPTION
    This script:
      1) Stops the Wired AutoConfig service (dot3svc).
      2) Removes ALL subkeys under HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces
         (each subkey typically represents a network interfaces TCP/IP parameters).
      3) Writes a LAN profile XML to C:\Temp\Ethernet.xml (EAP-TLS-based configuration).
      4) Exports & deletes existing LAN profiles on each Ethernet adapter.
      5) Adds the new LAN profile to the first matching Ethernet interface.
      6) Restarts dot3svc and waits up to 10 seconds for it to be Running.

    WARNING:
    - Deleting TCP/IP interface subkeys is destructive and may break networking, including static IPs.
      Use only in controlled scenarios. Create backups first and test in a lab.

AUTHOR
    Isaac Cooper

DATE
    2025-10-14
#>

# Stop wired autoconfig
Stop-Service dot3svc

#Define registery key path
$regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces"

# Confirm the path exists
if (Test-Path $regPath) {
    # Get all subkeys (each represents a network interface)
    $subKeys = Get-ChildItem -Path $regPath

    if ($subKeys.Count -eq 0) {
        Write-Host "No subkeys found under $regPath"
    } else {
        foreach ($key in $subKeys) {
            try {
                Write-Host "Removing: $($key.Name)" -ForegroundColor Yellow
                Remove-Item -Path $key.PSPath -Recurse -Force
            } catch {
                Write-Warning "Failed to remove $($key.Name): $($_.Exception.Message)"
            }
        }
        Write-Host "All subkeys removed from $regPath" -ForegroundColor Green
    }
} else {
    Write-Warning "Registry path not found: $regPath"
}

# Ensure the C:\Temp directory exists
$folderPath = "C:\Temp"
if (-not (Test-Path -Path $folderPath)) {
    New-Item -ItemType Directory -Path $folderPath | Out-Null
}

# Define the XML content (use raw XML, not HTML-encoded)
$xmlContent = @"
<LANProfile xmlns="http://www.microsoft.com/networking/LAN/profile/v1">
<MSM>
<security>
<OneXEnforced>false</OneXEnforced>
<OneXEnabled>true</OneXEnabled>
<OneX xmlns="http://www.microsoft.com/networking/OneX/v1">
<cacheUserData>true</cacheUserData>
<heldPeriod>90</heldPeriod>
<authPeriod>14</authPeriod>
<startPeriod>4</startPeriod>
<maxStart>5</maxStart>
<maxAuthFailures>15</maxAuthFailures>
<authMode>machine</authMode>
<EAPConfig>
<EapHostConfig xmlns="http://www.microsoft.com/provisioning/EapHostConfig">
<EapMethod>
<Type xmlns="http://www.microsoft.com/provisioning/EapCommon">13</Type>
<VendorId xmlns="http://www.microsoft.com/provisioning/EapCommon">0</VendorId>
<VendorType xmlns="http://www.microsoft.com/provisioning/EapCommon">0</VendorType>
<AuthorId xmlns="http://www.microsoft.com/provisioning/EapCommon">0</AuthorId>
</EapMethod>
<Config xmlns="http://www.microsoft.com/provisioning/EapHostConfig">
<Eap xmlns="http://www.microsoft.com/provisioning/BaseEapConnectionPropertiesV1">
<Type>13</Type>
<EapType xmlns="http://www.microsoft.com/provisioning/EapTlsConnectionPropertiesV1">
<CredentialsSource>
<CertificateStore>
<SimpleCertSelection>true</SimpleCertSelection>
</CertificateStore>
</CredentialsSource>
<ServerValidation>
<DisableUserPromptForServerValidation>true</DisableUserPromptForServerValidation>
<ServerNames>dalise01.forwardair.com</ServerNames>
<TrustedRootCA>7d d6 3c 93 f7 a6 d1 29 a1 44 8a 03 54 df 3e 09 b1 18 96 26 </TrustedRootCA>
</ServerValidation>
<DifferentUsername>false</DifferentUsername>
<PerformServerValidation xmlns="http://www.microsoft.com/provisioning/EapTlsConnectionPropertiesV2">false</PerformServerValidation>
<AcceptServerName xmlns="http://www.microsoft.com/provisioning/EapTlsConnectionPropertiesV2">false</AcceptServerName>
<TLSExtensions xmlns="http://www.microsoft.com/provisioning/EapTlsConnectionPropertiesV2">
<FilteringInfo xmlns="http://www.microsoft.com/provisioning/EapTlsConnectionPropertiesV3">
<CAHashList Enabled="true">
<IssuerHash>7d d6 3c 93 f7 a6 d1 29 a1 44 8a 03 54 df 3e 09 b1 18 96 26 </IssuerHash>
</CAHashList>
<EKUMapping>
<EKUMap>
<EKUName>Client Authentication</EKUName>
<EKUOID>1.3.6.1.5.5.7.3.2</EKUOID>
</EKUMap>
</EKUMapping>
<ClientAuthEKUList Enabled="true">
<EKUMapInList>
<EKUName>Client Authentication</EKUName>
</EKUMapInList>
</ClientAuthEKUList>
</FilteringInfo>
</TLSExtensions>
</EapType>
</Eap>
</Config>
</EapHostConfig>
</EAPConfig>
</OneX>
</security>
</MSM>
</LANProfile>
"@

# Save the XML content to a file
$xmlPath = Join-Path -Path $folderPath -ChildPath "Ethernet.xml"
$xmlContent | Out-File -FilePath $xmlPath -Encoding UTF8

# Get all Ethernet interfaces
$lanInterfaces = Get-NetAdapter | Where-Object { $_.InterfaceDescription -like "*Ethernet*" }

foreach ($adapter in $lanInterfaces) {
    $name = $adapter.Name
    $profilePath = "$env:TEMP\$name.xml"

    # Attempt to export the profile
    netsh lan export profile interface="$name" folder="$env:TEMP" > $null 2>&1

    if (Test-Path $profilePath) {
        # Delete the profile from the interface
        netsh lan delete profile interface="$name" > $null 2>&1
        Write-Output "Deleted LAN profile for interface: ${name}"
        Remove-Item -Path $profilePath -Force
    } else {
        Write-Output "No profile found for interface: ${name}"
    }
}

# Check if any valid interface was found
if ($lanInterfaces.Count -eq 0) {
    Write-Host "No active Ethernet interfaces found. Cannot apply profile." -ForegroundColor Red
    exit
}

# Use the first matching interface
$interfaceName = $lanInterfaces[0].Name
Write-Host "Applying profile to interface: $interfaceName" -ForegroundColor Cyan

# Apply the profile using netsh
netsh lan add profile filename="$xmlPath" interface="$interfaceName"

# Start wired autoconfig 
Set-Service -Name dot3svc -StartupType Automatic; `
$svc = Start-Service -Name dot3svc -PassThru -ErrorAction Stop; `
$svc.WaitForStatus('Running', [TimeSpan]::FromSeconds(10)); `
if ($svc.Status -eq 'Running') { Write-Host "`ndot3svc started and is Running.`n" } else { throw "`ndot3svc failed to reach Running within 10s.`n" }