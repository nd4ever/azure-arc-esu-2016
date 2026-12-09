#!/usr/bin/env pwsh
# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT
#Requires -Version 7.0
#Requires -Modules Az.Accounts

<#
.SYNOPSIS
    Activate Windows Server 2016 ESU licenses and link them to Azure Arc servers.
.DESCRIPTION
    Activates each <machine-name>-ESU2016 license and assigns it to its matching
    Arc machine. Validates the machine OS, license target, and region before
    activation. No Azure calls are made with -WhatIf.
.PARAMETER SubscriptionId
    Subscription containing the Arc machines and ESU licenses.
.PARAMETER TenantId
    Microsoft Entra tenant containing the service principal. When omitted, the
    script prompts for the tenant ID.
.PARAMETER ResourceGroup
    Resource group containing the Arc machines and ESU licenses. When omitted,
    the script prompts for it.
.PARAMETER AzureEnvironment
    Azure environment containing the subscription. When omitted, the script
    prompts for it and defaults to AzureCloud.
.PARAMETER MachineListPath
    Text file with one Windows Server 2016 Arc resource name per line. When
    omitted, the script prompts for the path.
.PARAMETER Credential
    Optional service principal credential: application ID as username and client
    secret as the secure password. When omitted, the script securely prompts for
    the service principal application ID and client secret.
.EXAMPLE
    .\esu_activate_and_link_2016.ps1 -SubscriptionId '<subscription-id>' -WhatIf
.EXAMPLE
    .\esu_activate_and_link_2016.ps1 -SubscriptionId '<subscription-id>'
.NOTES
    Use the same server list text file and resource group as esu_create_2016.ps1.
    Install Az.Accounts and Az.ConnectedMachine.
    Requires Microsoft.HybridCompute/licenses/read and write,
    Microsoft.HybridCompute/machines/read, and
    Microsoft.HybridCompute/machines/licenseProfiles/read and write.
    The service principal must exist in the supplied Microsoft Entra tenant.
    Machines require Connected Machine agent 1.62 or newer.
    Activation authorizes paid ESU coverage; billing begins January 13, 2027.
    If linking fails after activation, the license remains activated. Retry
    linking promptly, or deactivate the license to avoid unwanted billing.
    https://learn.microsoft.com/azure/azure-arc/servers/api-extended-security-updates?pivots=windows-server-2016
    https://learn.microsoft.com/azure/azure-arc/servers/prepare-extended-security-updates?pivots=windows-server-2016
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [guid]$SubscriptionId,

    [Parameter(Mandatory = $false)]
    [string]$TenantId,

    [Parameter(Mandatory = $false)]
    [string]$ResourceGroup,

    [Parameter(Mandatory = $false)]
    [string]$AzureEnvironment,

    [Parameter(Mandatory = $false)]
    [string]$MachineListPath,

    [Parameter(Mandatory = $false)]
    [PSCredential]$Credential
)

$ErrorActionPreference = 'Stop'

#region Main Execution
try {
        $DefaultMachineListPath = Join-Path $PSScriptRoot '2016machines.txt'
        if ([string]::IsNullOrWhiteSpace($MachineListPath)) {
            $PromptedPath = Read-Host "Arc server list file [$DefaultMachineListPath]"
            $MachineListPath = if ([string]::IsNullOrWhiteSpace($PromptedPath)) {
                $DefaultMachineListPath
            }
            else {
                $PromptedPath.Trim()
            }
        }
        if (-not (Test-Path -LiteralPath $MachineListPath -PathType Leaf)) {
            throw "Arc server list file not found: '$MachineListPath'."
        }

        $MachineNames = @(Get-Content -LiteralPath $MachineListPath |
            ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
        if ($MachineNames.Count -eq 0) {
            throw "No machine names were found in '$MachineListPath'."
        }
        foreach ($MachineName in $MachineNames) {
            if ($MachineName -notmatch '^[a-zA-Z0-9._-]{1,54}$') {
                throw "Invalid Arc machine resource name: '$MachineName'."
            }
        }

        if ([string]::IsNullOrWhiteSpace($ResourceGroup)) {
            $ResourceGroup = Read-Host 'Resource group containing the Arc machines and licenses'
            if ([string]::IsNullOrWhiteSpace($ResourceGroup)) {
                throw 'A resource group is required.'
            }
            $ResourceGroup = $ResourceGroup.Trim()
        }

        if ([string]::IsNullOrWhiteSpace($AzureEnvironment)) {
            $PromptedEnvironment = Read-Host 'Azure environment [AzureCloud]'
            $AzureEnvironment = if ([string]::IsNullOrWhiteSpace($PromptedEnvironment)) {
                'AzureCloud'
            }
            else {
                $PromptedEnvironment.Trim()
            }
        }
        $AzEnvironment = Get-AzEnvironment -Name $AzureEnvironment
        if (-not $AzEnvironment -or
            [string]::IsNullOrWhiteSpace($AzEnvironment.ResourceManagerUrl)) {
            throw "Azure environment '$AzureEnvironment' was not found or has no ARM endpoint."
        }
        $ArmEndpoint = $AzEnvironment.ResourceManagerUrl.TrimEnd('/')

        if ([string]::IsNullOrWhiteSpace($TenantId)) {
            $TenantId = Read-Host 'Microsoft Entra tenant ID'
        }
        $ParsedTenantId = [guid]::Empty
        if (-not [guid]::TryParse($TenantId.Trim(), [ref]$ParsedTenantId)) {
            throw "'$TenantId' is not a valid Microsoft Entra tenant ID."
        }
        $TenantId = $ParsedTenantId.ToString()

        $ApiVersion = '2026-09-01'
        if (-not $WhatIfPreference) {
            if (-not $Credential) {
                $ApplicationId = Read-Host 'Service principal application/client ID'
                if ([string]::IsNullOrWhiteSpace($ApplicationId)) {
                    throw 'A service principal application/client ID is required.'
                }

                $ClientSecret = Read-Host 'Service principal client secret' -AsSecureString
                if ($ClientSecret.Length -eq 0) {
                    throw 'A service principal client secret is required.'
                }

                $Credential = [PSCredential]::new($ApplicationId.Trim(), $ClientSecret)
            }

            $Context = (Connect-AzAccount -ServicePrincipal -Tenant $TenantId `
                -Subscription $SubscriptionId -Credential $Credential `
                -Environment $AzureEnvironment -Scope Process).Context
            if (-not $Context -or $Context.Tenant.Id -ne $TenantId -or
                $Context.Subscription.Id -ne $SubscriptionId -or
                $Context.Environment.Name -ne $AzureEnvironment) {
                throw "Unable to establish the required Az context for tenant '$TenantId', subscription '$SubscriptionId', and environment '$AzureEnvironment'."
            }
            $AccessToken = Get-AzAccessToken -TenantId $TenantId `
                -ResourceUrl $AzEnvironment.ResourceManagerUrl -AsSecureString -DefaultProfile $Context
            if ($AccessToken.TenantId -ne $TenantId) {
                throw 'The access token tenant does not match the required authentication tenant.'
            }
        }

        $FailureCount = 0
        foreach ($MachineName in $MachineNames) {
            $LicenseResourceId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.HybridCompute/licenses/$MachineName-ESU2016"
            $LicenseUrl = "${ArmEndpoint}${LicenseResourceId}?api-version=$ApiVersion"

            if ($PSCmdlet.ShouldProcess($MachineName, "Activate and link '$MachineName-ESU2016' (paid ESU coverage)")) {
                try {
                    $MachineResourceId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.HybridCompute/machines/$MachineName"
                    $MachineUrl = "${ArmEndpoint}${MachineResourceId}?api-version=$ApiVersion"
                    $MachineResponse = Invoke-WebRequest -Uri $MachineUrl -Method Get `
                        -Authentication Bearer -Token $AccessToken.Token -SkipHttpErrorCheck
                    if ($MachineResponse.StatusCode -eq 404) {
                        throw "Arc machine '$MachineName' was not found in resource group '$ResourceGroup'."
                    }
                    if ($MachineResponse.StatusCode -ne 200) {
                        throw "Arc machine lookup failed (HTTP $($MachineResponse.StatusCode)): $($MachineResponse.Content)"
                    }

                    $Machine = $MachineResponse.Content | ConvertFrom-Json
                    $MachineOperatingSystem = @(
                        $Machine.properties.osName
                        $Machine.properties.osSku
                        $Machine.properties.osVersion
                    ) -join ' '
                    if (-not (
                        $MachineOperatingSystem -match 'Windows Server\s+2016' -or
                        ($Machine.properties.osName -match '\bServer\b' -and
                            $Machine.properties.osVersion -match '^10\.0\.14393(?:\.|$)')
                    )) {
                        throw "Arc machine '$MachineName' must be running Windows Server 2016. Reported OS: '$($MachineOperatingSystem.Trim())'."
                    }

                    $LicenseResponse = Invoke-WebRequest -Uri $LicenseUrl -Method Get `
                        -Authentication Bearer -Token $AccessToken.Token -SkipHttpErrorCheck
                    if ($LicenseResponse.StatusCode -eq 404) {
                        throw "License '$MachineName-ESU2016' does not exist. Run esu_create_2016.ps1 first."
                    }
                    if ($LicenseResponse.StatusCode -ne 200) {
                        throw "License lookup failed (HTTP $($LicenseResponse.StatusCode)): $($LicenseResponse.Content)"
                    }
                    $License = $LicenseResponse.Content | ConvertFrom-Json
                    if ($License.properties.licenseDetails.target -ne 'Windows Server 2016') {
                        throw "License '$MachineName-ESU2016' does not target Windows Server 2016."
                    }
                    if (-not $Machine.location -or $License.location -ne $Machine.location) {
                        throw "License '$MachineName-ESU2016' must be in the same Azure region as '$MachineName'."
                    }

                    $LinkLicenseUrl = "${ArmEndpoint}$($Machine.id)/licenseProfiles/default?api-version=$ApiVersion"
                    $ExistingProfileResponse = Invoke-WebRequest -Uri $LinkLicenseUrl -Method Get `
                        -Authentication Bearer -Token $AccessToken.Token -SkipHttpErrorCheck
                    if ($ExistingProfileResponse.StatusCode -notin @(200, 404)) {
                        throw "License profile lookup failed (HTTP $($ExistingProfileResponse.StatusCode)): $($ExistingProfileResponse.Content)"
                    }

                    $LinkProperties = [ordered]@{}
                    $LinkLocation = $Machine.location
                    if ($ExistingProfileResponse.StatusCode -eq 200) {
                        $ExistingProfile = $ExistingProfileResponse.Content | ConvertFrom-Json
                        if ($ExistingProfile.location) {
                            $LinkLocation = $ExistingProfile.location
                        }
                        if ($ExistingProfile.properties) {
                            foreach ($Property in $ExistingProfile.properties.PSObject.Properties) {
                                $LinkProperties[$Property.Name] = $Property.Value
                            }
                        }
                    }

                    $UpdateBody = @{
                        properties = @{
                            licenseDetails = @{
                                state = 'Activated'
                            }
                        }
                    }
                    $BodyJson = $UpdateBody | ConvertTo-Json -Depth 4
                    Invoke-WebRequest -Uri $LicenseUrl -Method Patch -Body $BodyJson `
                        -Authentication Bearer -Token $AccessToken.Token -ContentType 'application/json'

                    $LinkProperties['esuProfile'] = @{
                        assignedLicense = $LicenseResourceId
                    }
                    $LinkBody = @{
                        location = $LinkLocation
                        properties = $LinkProperties
                    }
                    $BodyJson = $LinkBody | ConvertTo-Json -Depth 4
                    Invoke-WebRequest -Uri $LinkLicenseUrl -Method Put -Body $BodyJson `
                        -Authentication Bearer -Token $AccessToken.Token -ContentType 'application/json'
                    Write-Host "Activated and linked '$MachineName-ESU2016' to '$MachineName'." -ForegroundColor Green
                }
                catch {
                    $FailureCount++
                    Write-Error -Message "Processing '$MachineName' failed: $($_.Exception.Message)" -ErrorAction Continue
                }
            }
        }
        if ($FailureCount -gt 0) {
            throw "$FailureCount machine(s) could not be activated and linked."
        }
}
catch {
    Write-Error -Message "Activating or linking Windows Server 2016 ESU licenses failed: $($_.Exception.Message)" -ErrorAction Stop
}
#endregion Main Execution
