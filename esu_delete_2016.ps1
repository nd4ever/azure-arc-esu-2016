#!/usr/bin/env pwsh
# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT
#Requires -Version 7.0
#Requires -Modules Az.Accounts

<#
.SYNOPSIS
    Delete a machine's Windows Server 2016 Azure Arc ESU license.
.DESCRIPTION
    Deletes only <machine-name>-ESU2016 after checking its license target.
    Does not delete the Arc machine or its license profile.
    No Azure calls are made with -WhatIf.
.PARAMETER SubscriptionId
    Subscription containing the ESU license.
.PARAMETER TenantId
    Microsoft Entra tenant containing the identity. When omitted, the script
    prompts for the tenant ID.
.PARAMETER AuthenticationMode
    Use ServicePrincipal or interactive User authentication. Defaults to
    ServicePrincipal.
.PARAMETER ResourceGroup
    Resource group containing the ESU license. When omitted, the script prompts
    for it.
.PARAMETER AzureEnvironment
    Azure environment containing the subscription. When omitted, the script
    prompts for it and defaults to AzureCloud.
.PARAMETER MachineName
    Arc machine resource name used when creating the ESU license. When omitted,
    the script prompts for the machine name.
.PARAMETER Credential
    Optional ServicePrincipal credential: application ID as username and client
    secret as the secure password. When omitted in ServicePrincipal mode, the
    script securely prompts for both values. Not valid in User mode.
.EXAMPLE
    .\esu_delete_2016.ps1 -SubscriptionId '<subscription-id>' -MachineName 'server2016' -WhatIf
.EXAMPLE
    .\esu_delete_2016.ps1 -SubscriptionId '<subscription-id>' -MachineName 'server2016'
.EXAMPLE
    .\esu_delete_2016.ps1 -SubscriptionId '<subscription-id>' -MachineName 'server2016' -AuthenticationMode User
.NOTES
    Install Az.Accounts. Requires Microsoft.HybridCompute/licenses/read and delete.
    The identity must exist in the supplied Microsoft Entra tenant.
    Unlink any machines from the license before deleting it.
    Deleting an ESU license removes the coverage provided by that license.
    https://learn.microsoft.com/azure/azure-arc/servers/api-extended-security-updates?pivots=windows-server-2016
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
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
    [string]$MachineName,

    [Parameter(Mandatory = $false)]
    [PSCredential]$Credential
)

$ErrorActionPreference = 'Stop'

#region Main Execution
try {
        if ([string]::IsNullOrWhiteSpace($MachineName)) {
            $MachineName = Read-Host 'Arc machine resource name'
        }
        $MachineName = $MachineName.Trim()
        if ($MachineName -notmatch '^[a-zA-Z0-9._-]{1,54}$') {
            throw "'$MachineName' is not a valid Arc machine resource name."
        }

        if ([string]::IsNullOrWhiteSpace($ResourceGroup)) {
            $ResourceGroup = Read-Host 'Resource group containing the ESU license'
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
        $LicenseResourceId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.HybridCompute/licenses/$MachineName-ESU2016"
        $LicenseUrl = "${ArmEndpoint}${LicenseResourceId}?api-version=$ApiVersion"

        if ($PSCmdlet.ShouldProcess($LicenseResourceId, 'Delete Windows Server 2016 ESU license')) {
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

            $LicenseResponse = Invoke-WebRequest -Uri $LicenseUrl -Method Get `
                -Authentication Bearer -Token $AccessToken.Token -SkipHttpErrorCheck
            if ($LicenseResponse.StatusCode -eq 404) {
                throw "License '$MachineName-ESU2016' was not found."
            }
            if ($LicenseResponse.StatusCode -ne 200) {
                throw "License lookup failed (HTTP $($LicenseResponse.StatusCode)): $($LicenseResponse.Content)"
            }

            $License = $LicenseResponse.Content | ConvertFrom-Json
            if ($License.properties.licenseType -ne 'ESU' -or
                $License.properties.licenseDetails.target -ne 'Windows Server 2016') {
                throw "License '$MachineName-ESU2016' is not a Windows Server 2016 ESU license; it was not deleted."
            }

            $DeleteResponse = Invoke-WebRequest -Uri $LicenseUrl -Method Delete `
                -Authentication Bearer -Token $AccessToken.Token -SkipHttpErrorCheck
            if ($DeleteResponse.StatusCode -notin @(200, 202, 204)) {
                if ($DeleteResponse.StatusCode -eq 409) {
                    throw "License '$MachineName-ESU2016' is still linked to an Arc resource. Unlink it before deleting: $($DeleteResponse.Content)"
                }
                throw "License deletion failed (HTTP $($DeleteResponse.StatusCode)): $($DeleteResponse.Content)"
            }
            Write-Host "Deleted license '$MachineName-ESU2016'." -ForegroundColor Green
        }
}
catch {
    Write-Error -Message "Deleting the Windows Server 2016 ESU license failed: $($_.Exception.Message)" -ErrorAction Stop
}
#endregion Main Execution
