#Requires -Modules Pester
# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT
#Requires -Version 7.0

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:RepoRoot 'EsuAuthentication.psm1') -Force
    $script:MachineListPath = Join-Path $TestDrive 'machines.txt'
    Set-Content -LiteralPath $script:MachineListPath -Value 'server2016-01'
}

Describe 'Get-EsuAccessToken' -Tag 'Unit' {
    BeforeEach {
        $script:Parameters = @{
            SubscriptionId = [guid]'11111111-1111-1111-1111-111111111111'
            TenantId = '72f988bf-86f1-41af-91ab-2d7cd011db47'
            AzureEnvironment = 'AzureCloud'
            ResourceUrl = 'https://management.azure.com/'
        }
        $script:ExpectedContext = [pscustomobject]@{
            Account = [pscustomobject]@{ Type = 'User' }
            Tenant = [pscustomobject]@{ Id = $script:Parameters.TenantId }
            Subscription = [pscustomobject]@{ Id = $script:Parameters.SubscriptionId.ToString() }
            Environment = [pscustomobject]@{ Name = 'AzureCloud' }
        }
        $script:CachedContext = $script:ExpectedContext |
            ConvertTo-Json -Depth 3 | ConvertFrom-Json
        $script:Secret = [securestring]::new()
        $script:Secret.AppendChar('x')
        $script:ServicePrincipalCredential = [PSCredential]::new(
            '22222222-2222-2222-2222-222222222222', $script:Secret
        )
        $script:Token = [pscustomobject]@{
            TenantId = $script:Parameters.TenantId
            Token = $script:Secret
        }

        Mock Get-AzContext { $script:CachedContext } -ModuleName EsuAuthentication
        Mock Connect-AzAccount {
            [pscustomobject]@{ Context = $script:ExpectedContext }
        } -ModuleName EsuAuthentication
        Mock Get-AzAccessToken { $script:Token } -ModuleName EsuAuthentication `
            -RemoveParameterType DefaultProfile
        Mock Read-Host { throw "Unexpected prompt: $Prompt" } -ModuleName EsuAuthentication
    }

    It 'reuses a matching user context without prompting or signing in again' {
        $Result = Get-EsuAccessToken @script:Parameters -AuthenticationMode User

        $Result | Should -Be $script:Token
        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication -Times 0 -Exactly
        Should -Invoke Read-Host -ModuleName EsuAuthentication -Times 0 -Exactly
        Should -Invoke Get-AzAccessToken -ModuleName EsuAuthentication -Times 1 -Exactly `
            -ParameterFilter {
                $TenantId -eq $script:Parameters.TenantId -and
                $ResourceUrl -eq $script:Parameters.ResourceUrl -and
                $AsSecureString -and
                $DefaultProfile -eq $script:CachedContext
            }
    }

    It 'starts user sign-in when the current context has <Mismatch>' -ForEach @(
        @{ Mismatch = 'no account' }
        @{ Mismatch = 'a service principal' }
        @{ Mismatch = 'another tenant' }
        @{ Mismatch = 'another subscription' }
        @{ Mismatch = 'another environment' }
    ) {
        switch ($Mismatch) {
            'no account' { $script:CachedContext = $null }
            'a service principal' { $script:CachedContext.Account.Type = 'ServicePrincipal' }
            'another tenant' {
                $script:CachedContext.Tenant.Id = '33333333-3333-3333-3333-333333333333'
            }
            'another subscription' {
                $script:CachedContext.Subscription.Id = '44444444-4444-4444-4444-444444444444'
            }
            'another environment' { $script:CachedContext.Environment.Name = 'AzureUSGovernment' }
        }

        $Result = Get-EsuAccessToken @script:Parameters -AuthenticationMode User

        $Result | Should -Be $script:Token
        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication -Times 1 -Exactly `
            -ParameterFilter {
                -not $ServicePrincipal -and -not $Credential -and
                $Tenant -eq $script:Parameters.TenantId -and
                $Subscription -eq $script:Parameters.SubscriptionId -and
                $Environment -eq $script:Parameters.AzureEnvironment -and
                $Scope -eq 'Process'
            }
        Should -Invoke Get-AzAccessToken -ModuleName EsuAuthentication -Times 1 -Exactly `
            -ParameterFilter { $DefaultProfile -eq $script:ExpectedContext }
    }

    It 'uses the supplied service principal even when a user is already signed in' {
        $script:ExpectedContext.Account.Type = 'ServicePrincipal'

        Get-EsuAccessToken @script:Parameters -AuthenticationMode ServicePrincipal `
            -Credential $script:ServicePrincipalCredential | Out-Null

        Should -Invoke Get-AzContext -ModuleName EsuAuthentication -Times 0 -Exactly
        Should -Invoke Read-Host -ModuleName EsuAuthentication -Times 0 -Exactly
        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication -Times 1 -Exactly `
            -ParameterFilter {
                $ServicePrincipal -and $Credential -eq $script:ServicePrincipalCredential -and
                $Tenant -eq $script:Parameters.TenantId -and
                $Subscription -eq $script:Parameters.SubscriptionId -and
                $Environment -eq $script:Parameters.AzureEnvironment -and
                $Scope -eq 'Process'
            }
    }

    It 'prompts for an omitted mode and selects <Mode>' -ForEach @(
        @{ Selection = ' User '; Mode = 'User'; Connections = 0 }
        @{ Selection = ''; Mode = 'ServicePrincipal'; Connections = 1 }
    ) {
        $script:Selection = $Selection
        Mock Read-Host { $script:Selection } -ModuleName EsuAuthentication `
            -ParameterFilter { $Prompt -like 'Authentication mode*' }
        $CallParameters = $script:Parameters.Clone()
        if ($Mode -eq 'ServicePrincipal') {
            $CallParameters.Credential = $script:ServicePrincipalCredential
            $script:ExpectedContext.Account.Type = 'ServicePrincipal'
        }

        Get-EsuAccessToken @CallParameters | Out-Null

        Should -Invoke Read-Host -ModuleName EsuAuthentication -Times 1 -Exactly `
            -ParameterFilter { $Prompt -like 'Authentication mode*' }
        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication `
            -Times $Connections -Exactly
    }

    It 'securely prompts for service principal credentials when they are omitted' {
        $script:ExpectedContext.Account.Type = 'ServicePrincipal'
        Mock Read-Host { $script:ServicePrincipalCredential.UserName } -ModuleName EsuAuthentication `
            -ParameterFilter { $Prompt -eq 'Service principal application/client ID' }
        Mock Read-Host { $script:Secret } -ModuleName EsuAuthentication `
            -ParameterFilter { $Prompt -eq 'Service principal client secret' -and $AsSecureString }

        Get-EsuAccessToken @script:Parameters -AuthenticationMode ServicePrincipal | Out-Null

        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication -Times 1 -Exactly `
            -ParameterFilter {
                $ServicePrincipal -and
                $Credential.UserName -eq $script:ServicePrincipalCredential.UserName -and
                $Credential.Password -eq $script:Secret
            }
    }

    It 'rejects an invalid prompted mode before authentication' {
        Mock Read-Host { 'UnsupportedMode' } -ModuleName EsuAuthentication `
            -ParameterFilter { $Prompt -like 'Authentication mode*' }

        { Get-EsuAccessToken @script:Parameters } |
            Should -Throw '*must be ServicePrincipal or User*'

        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication -Times 0 -Exactly
        Should -Invoke Get-AzAccessToken -ModuleName EsuAuthentication -Times 0 -Exactly
    }

    It 'rejects service principal credentials in User mode' {
        {
            Get-EsuAccessToken @script:Parameters -AuthenticationMode User `
                -Credential $script:ServicePrincipalCredential
        } | Should -Throw '*Credential cannot be used with User authentication*'

        Should -Invoke Get-AzContext -ModuleName EsuAuthentication -Times 0 -Exactly
        Should -Invoke Connect-AzAccount -ModuleName EsuAuthentication -Times 0 -Exactly
    }

    It 'rejects a signed-in context with <Mismatch> before requesting a token' -ForEach @(
        @{ Mismatch = 'another tenant' }
        @{ Mismatch = 'a service principal account' }
    ) {
        $script:CachedContext = $null
        if ($Mismatch -eq 'another tenant') {
            $script:ExpectedContext.Tenant.Id = '33333333-3333-3333-3333-333333333333'
        }
        else {
            $script:ExpectedContext.Account.Type = 'ServicePrincipal'
        }

        { Get-EsuAccessToken @script:Parameters -AuthenticationMode User } |
            Should -Throw '*Unable to establish*'

        Should -Invoke Get-AzAccessToken -ModuleName EsuAuthentication -Times 0 -Exactly
    }

    It 'rejects a token from another tenant' {
        $script:Token.TenantId = '33333333-3333-3333-3333-333333333333'

        { Get-EsuAccessToken @script:Parameters -AuthenticationMode User } |
            Should -Throw '*access token tenant does not match*'
    }
}

Describe 'Authentication entry point in <ScriptName>' -Tag 'Unit' -ForEach @(
    @{ ScriptName = 'esu_create_2016.ps1' }
    @{ ScriptName = 'esu_activate_and_link_2016.ps1' }
    @{ ScriptName = 'esu_delete_2016.ps1' }
) {
    BeforeEach {
        $script:EntryParameters = @{
            SubscriptionId = '11111111-1111-1111-1111-111111111111'
            TenantId = '72f988bf-86f1-41af-91ab-2d7cd011db47'
            ResourceGroup = 'test-rg'
            AzureEnvironment = 'AzureCloud'
            Confirm = $false
        }
        if ($ScriptName -eq 'esu_delete_2016.ps1') {
            $script:EntryParameters.MachineName = 'server2016-01'
        }
        else {
            $script:EntryParameters.MachineListPath = $script:MachineListPath
        }
        if ($ScriptName -eq 'esu_create_2016.ps1') {
            $script:EntryParameters.Region = 'eastus'
            $script:EntryParameters.LicenseEdition = 'Standard'
            $script:EntryParameters.LicenseCoreType = 'Virtual'
            $script:EntryParameters.Processors = 8
        }
        Mock Import-Module {}
        Mock Get-AzEnvironment {
            [pscustomobject]@{ ResourceManagerUrl = 'https://management.azure.com/' }
        }
        Mock Get-EsuAccessToken { throw 'Authentication sentinel' }
        Mock Read-Host { throw "Unexpected prompt: $Prompt" }
        Mock Invoke-WebRequest { throw 'Unexpected network request' }
    }

    It 'forwards <Mode> to the shared authentication helper' -ForEach @(
        @{ Mode = 'User' }
        @{ Mode = 'ServicePrincipal' }
        @{ Mode = '' }
    ) {
        $script:Mode = $Mode
        if ($Mode) {
            $script:EntryParameters.AuthenticationMode = $Mode
        }

        { & (Join-Path $script:RepoRoot $ScriptName) @script:EntryParameters } |
            Should -Throw '*Authentication sentinel*'

        Should -Invoke Get-EsuAccessToken -Times 1 -Exactly -ParameterFilter {
            $AuthenticationMode -eq $script:Mode -and
            $SubscriptionId -eq $script:EntryParameters.SubscriptionId -and
            $TenantId -eq $script:EntryParameters.TenantId -and
            $AzureEnvironment -eq 'AzureCloud' -and
            $ResourceUrl -eq 'https://management.azure.com/'
        }
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'does not prompt for authentication or contact Azure with WhatIf' {
        & (Join-Path $script:RepoRoot $ScriptName) @script:EntryParameters -WhatIf

        Should -Invoke Get-EsuAccessToken -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }
}

AfterAll {
    Remove-Module EsuAuthentication -Force -ErrorAction SilentlyContinue
}
