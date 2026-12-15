#!/usr/bin/env pwsh
# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT
#Requires -Version 7.0
#Requires -Modules Az.Accounts

<#
.SYNOPSIS
    Create deactivated Windows Server 2016 ESU licenses for Azure Arc servers.
.DESCRIPTION
    Creates one <machine-name>-ESU2016 license per machine listed in the input file.
    When omitted, license edition, core type, and core count are prompted once
    per run. The selections apply to every license in the input file.
    Existing licenses are not overwritten. No Azure calls are made with -WhatIf.
.PARAMETER SubscriptionId
    Subscription containing the Arc machines and ESU licenses.
.PARAMETER TenantId
    Microsoft Entra tenant containing the identity. When omitted, the script
    prompts for the tenant ID.
.PARAMETER AuthenticationMode
    Use ServicePrincipal or interactive User authentication. Defaults to
    ServicePrincipal.
.PARAMETER ResourceGroup
    Resource group containing the Arc machines and ESU licenses. When omitted,
    the script prompts for it.
.PARAMETER AzureEnvironment
    Azure environment containing the subscription. When omitted, the script
    prompts for it and defaults to AzureCloud.
.PARAMETER Region
    Azure region for all licenses. When omitted, the script prompts once. All
    listed Arc machines must be in this region.
.PARAMETER MachineListPath
    Text file with one Windows Server 2016 Arc resource name per line. When
    omitted, the script prompts for the path.
.PARAMETER LicenseEdition
    Standard or Datacenter. Virtual-core licenses must use Standard.
    When omitted, the script prompts once and defaults to Standard.
.PARAMETER LicenseCoreType
    Virtual for virtual machines or Physical for physical-core licensing.
    Also accepts vCore or pCore. When omitted, the script prompts once and
    defaults to Virtual.
.PARAMETER Processors
    Licensed core count per license: at least 8 virtual or 16 physical cores.
    When omitted, the script prompts once and defaults to the minimum for the
    selected core type.
.PARAMETER Credential
    Optional ServicePrincipal credential: application ID as username and client
    secret as the secure password. When omitted in ServicePrincipal mode, the
    script securely prompts for both values. Not valid in User mode.
.EXAMPLE
    .\esu_create_2016.ps1 -SubscriptionId '<subscription-id>' -WhatIf
.EXAMPLE
    .\esu_create_2016.ps1 -SubscriptionId '<subscription-id>'
.EXAMPLE
    .\esu_create_2016.ps1 -SubscriptionId '<subscription-id>' -AuthenticationMode User
.NOTES
    The input file contains one Arc machine resource name per line.
    Install Az.Accounts. Requires Microsoft.HybridCompute/machines/read and
    Microsoft.HybridCompute/licenses/read and write.
    The identity must exist in the supplied Microsoft Entra tenant.
    Software Assurance, an eligible server subscription, or SPLA is required.
    Licenses remain deactivated until esu_activate_and_link_2016.ps1 is run.
    Windows Server 2016 ESU billing begins January 13, 2027.
    https://learn.microsoft.com/azure/azure-arc/servers/api-extended-security-updates?pivots=windows-server-2016
    https://learn.microsoft.com/azure/azure-arc/servers/license-extended-security-updates?pivots=windows-server-2016
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [guid]$SubscriptionId,

    [Parameter(Mandatory = $false)]
    [string]$TenantId,

    [Parameter(Mandatory = $false)]
    [ValidateSet('ServicePrincipal', 'User')]
    [string]$AuthenticationMode = 'ServicePrincipal',

    [Parameter(Mandatory = $false)]
    [string]$ResourceGroup,

    [Parameter(Mandatory = $false)]
    [string]$AzureEnvironment,

    [Parameter(Mandatory = $false)]
    [string]$Region,

    [Parameter(Mandatory = $false)]
    [string]$MachineListPath,

    [Parameter(Mandatory = $false)]
    [string]$LicenseEdition,

    [Parameter(Mandatory = $false)]
    [string]$LicenseCoreType,

    [Parameter(Mandatory = $false)]
    [int]$Processors,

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

        if ([string]::IsNullOrWhiteSpace($Region)) {
            $Region = Read-Host 'Azure region for all licenses'
            if ([string]::IsNullOrWhiteSpace($Region)) {
                throw 'An Azure region is required.'
            }
            $Region = $Region.Trim()
        }

        if ([string]::IsNullOrWhiteSpace($LicenseEdition)) {
            $PromptedEdition = Read-Host 'ESU license edition (Standard or Datacenter) [Standard]'
            $LicenseEdition = if ([string]::IsNullOrWhiteSpace($PromptedEdition)) {
                'Standard'
            }
            else {
                $PromptedEdition.Trim()
            }
        }
        if ($LicenseEdition -notin @('Standard', 'Datacenter')) {
            throw "License edition '$LicenseEdition' must be Standard or Datacenter."
        }

        if ([string]::IsNullOrWhiteSpace($LicenseCoreType)) {
            $PromptedCoreType = Read-Host 'License core type (Virtual or Physical) [Virtual]'
            $LicenseCoreType = if ([string]::IsNullOrWhiteSpace($PromptedCoreType)) {
                'Virtual'
            }
            else {
                $PromptedCoreType.Trim()
            }
        }
        $LicenseCoreType = switch ($LicenseCoreType) {
            { $_ -in @('Virtual', 'vCore') } { 'vCore' }
            { $_ -in @('Physical', 'pCore') } { 'pCore' }
            default {
                throw "License core type '$LicenseCoreType' must be Virtual (vCore) or Physical (pCore)."
            }
        }

        if ($Processors -eq 0) {
            $DefaultProcessors = if ($LicenseCoreType -eq 'pCore') { 16 } else { 8 }
            $PromptedProcessors = Read-Host "Licensed core count per license [$DefaultProcessors]"
            $Processors = if ([string]::IsNullOrWhiteSpace($PromptedProcessors)) {
                $DefaultProcessors
            }
            else {
                $ParsedProcessors = 0
                if (-not [int]::TryParse($PromptedProcessors, [ref]$ParsedProcessors)) {
                    throw "'$PromptedProcessors' is not a valid core count."
                }
                $ParsedProcessors
            }
        }
        if ($Processors -lt 8 -or $Processors -gt 10000) {
            throw 'Licensed core count must be between 8 and 10000.'
        }
        if ($LicenseCoreType -eq 'pCore' -and $Processors -lt 16) {
            throw 'Physical-core ESU licenses require at least 16 cores.'
        }
        if ($LicenseCoreType -eq 'vCore' -and $LicenseEdition -ne 'Standard') {
            throw 'Virtual-core ESU licenses must use the Standard edition.'
        }

        $ApiVersion = '2026-09-01'
        if (-not $WhatIfPreference) {
            if ($AuthenticationMode -eq 'ServicePrincipal') {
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
            }
            else {
                if ($Credential) {
                    throw 'Credential cannot be used with User authentication.'
                }
                $Context = (Connect-AzAccount -Tenant $TenantId `
                    -Subscription $SubscriptionId -Environment $AzureEnvironment `
                    -Scope Process).Context
            }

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

        foreach ($MachineName in $MachineNames) {
            $LicenseResourceId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.HybridCompute/licenses/$MachineName-ESU2016"
            $LicenseUrl = "${ArmEndpoint}${LicenseResourceId}?api-version=$ApiVersion"

            if ($PSCmdlet.ShouldProcess($LicenseResourceId, 'Create deactivated Windows Server 2016 ESU license')) {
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
                if ($Machine.location -ne $Region) {
                    throw "Arc machine '$MachineName' is in '$($Machine.location)', not the selected region '$Region'."
                }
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

                $ExistingLicense = Invoke-WebRequest -Uri $LicenseUrl -Method Get `
                    -Authentication Bearer -Token $AccessToken.Token -SkipHttpErrorCheck
                if ($ExistingLicense.StatusCode -eq 200) {
                    Write-Warning "License '$MachineName-ESU2016' already exists. Skipping '$MachineName'."
                    continue
                }
                if ($ExistingLicense.StatusCode -ne 404) {
                    throw "License lookup failed (HTTP $($ExistingLicense.StatusCode)): $($ExistingLicense.Content)"
                }

                $CreateBody = @{
                    location = $Region
                    properties = @{
                        licenseType = 'ESU'
                        licenseDetails = @{
                            state = 'Deactivated'
                            target = 'Windows Server 2016'
                            edition = $LicenseEdition
                            type = $LicenseCoreType
                            processors = $Processors
                        }
                    }
                }
                $BodyJson = $CreateBody | ConvertTo-Json -Depth 4
                Invoke-WebRequest -Uri $LicenseUrl -Method Put -Body $BodyJson `
                    -Authentication Bearer -Token $AccessToken.Token -ContentType 'application/json'
                Write-Host "Created deactivated license '$MachineName-ESU2016' for '$MachineName'." -ForegroundColor Green
            }
        }
}
catch {
    Write-Error -Message "Creating Windows Server 2016 ESU licenses failed: $($_.Exception.Message)" -ErrorAction Stop
}
#endregion Main Execution
