# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT
# EsuAuthentication.psm1
# Purpose: Share authentication selection and context validation across ESU scripts.
#Requires -Version 7.0
#Requires -Modules Az.Accounts

$ErrorActionPreference = 'Stop'

function Get-EsuAccessToken {
    <#
    .SYNOPSIS
        Obtain an ARM token using a service principal or the signed-in user.
    .PARAMETER SubscriptionId
        Subscription that the authenticated context must target.
    .PARAMETER TenantId
        Microsoft Entra tenant that the context and token must belong to.
    .PARAMETER AzureEnvironment
        Azure environment that the authenticated context must target.
    .PARAMETER ResourceUrl
        Resource Manager URL for the selected Azure environment.
    .PARAMETER AuthenticationMode
        ServicePrincipal or User. When omitted, prompts with ServicePrincipal
        as the default choice. User reuses a matching current user context,
        or starts interactive sign-in when no matching user context exists.
    .PARAMETER Credential
        Optional service principal application ID and secure client secret.
        When omitted in ServicePrincipal mode, prompts securely.
    .OUTPUTS
        Microsoft.Azure.Commands.Profile.Models.PSSecureAccessToken
    .EXAMPLE
        Get-EsuAccessToken -SubscriptionId '<subscription-id>' -TenantId '<tenant-id>' -AzureEnvironment AzureCloud -ResourceUrl 'https://management.azure.com/' -AuthenticationMode User
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Azure.Commands.Profile.Models.PSSecureAccessToken])]
    param(
        [Parameter(Mandatory = $true)]
        [guid]$SubscriptionId,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$AzureEnvironment,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ResourceUrl,

        [Parameter(Mandatory = $false)]
        [string]$AuthenticationMode,

        [Parameter(Mandatory = $false)]
        [PSCredential]$Credential
    )

    if ([string]::IsNullOrWhiteSpace($AuthenticationMode)) {
        $PromptedMode = Read-Host 'Authentication mode (ServicePrincipal or User) [ServicePrincipal]'
        $AuthenticationMode = if ([string]::IsNullOrWhiteSpace($PromptedMode)) {
            'ServicePrincipal'
        }
        else {
            $PromptedMode.Trim()
        }
    }
    if ($AuthenticationMode -notin @('ServicePrincipal', 'User')) {
        throw "Authentication mode '$AuthenticationMode' must be ServicePrincipal or User."
    }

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
            -Environment $AzureEnvironment -Scope Process -ErrorAction Stop).Context
    }
    else {
        if ($Credential) {
            throw 'Credential cannot be used with User authentication.'
        }
        $Context = Get-AzContext -ErrorAction Stop
        if (-not $Context -or $Context.Account.Type -ne 'User' -or
            $Context.Tenant.Id -ne $TenantId -or
            $Context.Subscription.Id -ne $SubscriptionId -or
            $Context.Environment.Name -ne $AzureEnvironment) {
            $Context = (Connect-AzAccount -Tenant $TenantId `
                -Subscription $SubscriptionId -Environment $AzureEnvironment `
                -Scope Process -ErrorAction Stop).Context
        }
    }

    if (-not $Context -or $Context.Account.Type -ne $AuthenticationMode -or
        $Context.Tenant.Id -ne $TenantId -or
        $Context.Subscription.Id -ne $SubscriptionId -or
        $Context.Environment.Name -ne $AzureEnvironment) {
        throw "Unable to establish a '$AuthenticationMode' Az context for tenant '$TenantId', subscription '$SubscriptionId', and environment '$AzureEnvironment'."
    }
    $AccessToken = Get-AzAccessToken -TenantId $TenantId -ResourceUrl $ResourceUrl `
        -AsSecureString -DefaultProfile $Context -ErrorAction Stop
    if (-not $AccessToken -or $AccessToken.TenantId -ne $TenantId) {
        throw 'The access token tenant does not match the required authentication tenant.'
    }
    return $AccessToken
}

Export-ModuleMember -Function @('Get-EsuAccessToken')
