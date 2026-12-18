#Requires -Modules Pester
# Copyright (c) Microsoft Corporation.
# SPDX-License-Identifier: MIT
#Requires -Version 7.0

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ScriptPath = Join-Path $script:RepoRoot 'esu_activate_and_link_2016.ps1'
    Import-Module (Join-Path $script:RepoRoot 'EsuAuthentication.psm1') -Force
    $script:MachineListPath = Join-Path $TestDrive 'activation-machines.txt'
    Set-Content -LiteralPath $script:MachineListPath -Value 'server2016-01'
}

Describe 'Activating and linking Windows Server 2016 licenses' -Tag 'Unit' {
    BeforeEach {
        $script:RunParameters = @{
            SubscriptionId = '11111111-1111-1111-1111-111111111111'
            TenantId = '72f988bf-86f1-41af-91ab-2d7cd011db47'
            ResourceGroup = 'test-rg'
            AzureEnvironment = 'AzureCloud'
            MachineListPath = $script:MachineListPath
            AuthenticationMode = 'User'
            Confirm = $false
        }
        $ResourcePrefix = "/subscriptions/$($script:RunParameters.SubscriptionId)/resourceGroups/test-rg/providers/Microsoft.HybridCompute"
        $script:MachineId = "$ResourcePrefix/machines/server2016-01"
        $script:LicenseId = "$ResourcePrefix/licenses/server2016-01-ESU2016"
        $script:MachineUrl = "https://management.azure.com$($script:MachineId)?api-version=2026-09-01"
        $script:LicenseUrl = "https://management.azure.com$($script:LicenseId)?api-version=2026-09-01"
        $script:ProfileUrl = "https://management.azure.com$($script:MachineId)/licenseProfiles/default?api-version=2026-09-01"
        $script:ExistingProfile = [pscustomobject]@{
            location = 'eastus'
            tags = @{ Keep = 'existing-tag' }
            properties = [pscustomobject]@{
                esuProfile = [pscustomobject]@{
                    assignedLicense = $null
                    esuEligibility = 'Eligible'
                }
                productProfile = @{ productType = 'WindowsServer' }
                softwareAssurance = @{ softwareAssuranceCustomer = $true }
            }
        }
        $script:MissingProfile = $false
        $script:ProfileReadCount = 0
        $script:PendingVerificationReads = 0
        $script:VerificationStatusCode = 200
        $script:LinkStatusCode = 200
        $script:ProfileUpdates = [System.Collections.Generic.List[object]]::new()
        $SecureToken = [securestring]::new()
        $SecureToken.AppendChar('x')
        $script:AccessToken = [pscustomobject]@{ Token = $SecureToken }

        Mock Import-Module {}
        Mock Get-AzEnvironment {
            [pscustomobject]@{ ResourceManagerUrl = 'https://management.azure.com/' }
        }
        Mock Get-EsuAccessToken { $script:AccessToken }
        Mock Read-Host { throw "Unexpected prompt: $Prompt" }
        Mock Start-Sleep {}
        Mock Write-Host {}
        Mock Write-Error {} -ParameterFilter { $ErrorAction -eq 'Continue' }
        Mock Invoke-WebRequest {
            if ($Method -eq 'Get' -and $Uri -eq $script:MachineUrl) {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content = @{
                        id = $script:MachineId
                        location = 'eastus'
                        properties = @{ osName = 'Windows Server 2016' }
                    } | ConvertTo-Json -Depth 4
                }
            }
            if ($Method -eq 'Get' -and $Uri -eq $script:LicenseUrl) {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content = @{
                        location = 'eastus'
                        properties = @{
                            licenseType = 'ESU'
                            licenseDetails = @{ target = 'Windows Server 2016' }
                        }
                    } | ConvertTo-Json -Depth 4
                }
            }
            if ($Method -eq 'Get' -and $Uri -eq $script:ProfileUrl) {
                $script:ProfileReadCount++
                if ($script:ProfileReadCount -eq 1) {
                    return [pscustomobject]@{
                        StatusCode = if ($script:MissingProfile) { 404 } else { 200 }
                        Content = $script:ExistingProfile | ConvertTo-Json -Depth 5
                        Headers = @{}
                    }
                }
                $VerifiedAssignment = $script:LicenseId
                if ($script:PendingVerificationReads -gt 0) {
                    $script:PendingVerificationReads--
                    $VerifiedAssignment = $null
                }
                return [pscustomobject]@{
                    StatusCode = $script:VerificationStatusCode
                    Content = @{
                        properties = @{
                            esuProfile = @{ assignedLicense = $VerifiedAssignment }
                        }
                    } | ConvertTo-Json -Depth 4
                }
            }
            if ($Method -eq 'Patch' -and $Uri -eq $script:LicenseUrl) {
                return [pscustomobject]@{ StatusCode = 200; Content = '{}' }
            }
            if ($Method -in @('Patch', 'Put') -and $Uri -eq $script:ProfileUrl) {
                $script:ProfileUpdates.Add([pscustomobject]@{
                    Method = $Method
                    Body = $Body | ConvertFrom-Json
                    Headers = $Headers
                })
                return [pscustomobject]@{
                    StatusCode = $script:LinkStatusCode
                    Content = '{}'
                }
            }
            throw "Unexpected HTTP request: $Method $Uri"
        }
    }

    It 'PATCHes an existing profile without an ETag when its assignment is <Assignment>' -ForEach @(
        @{ Assignment = 'empty' }
        @{ Assignment = 'already the requested license' }
    ) {
        if ($Assignment -ne 'empty') {
            $script:ExistingProfile.properties.esuProfile.assignedLicense = $script:LicenseId
        }

        { . $script:ScriptPath @script:RunParameters | Out-Null } | Should -Not -Throw

        $script:ProfileUpdates | Should -HaveCount 1
        $Update = $script:ProfileUpdates[0]
        $Update.Method | Should -Be 'Patch'
        $Update.Headers | Should -BeNullOrEmpty
        $Update.Body.PSObject.Properties.Name | Should -Be 'properties'
        $Update.Body.properties.PSObject.Properties.Name | Should -Be 'esuProfile'
        $Update.Body.properties.esuProfile.assignedLicense | Should -Be $script:LicenseId
        $script:ProfileReadCount | Should -Be 2
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'Patch' -and $Uri -eq $script:LicenseUrl
        }
    }

    It 'creates a missing profile with PUT and the machine location' {
        $script:MissingProfile = $true
        $script:LinkStatusCode = 201

        { . $script:ScriptPath @script:RunParameters | Out-Null } | Should -Not -Throw

        $script:ProfileUpdates | Should -HaveCount 1
        $Update = $script:ProfileUpdates[0]
        $Update.Method | Should -Be 'Put'
        $Update.Headers | Should -BeNullOrEmpty
        $Update.Body.location | Should -Be 'eastus'
        $Update.Body.properties.esuProfile.assignedLicense | Should -Be $script:LicenseId
        $script:ProfileReadCount | Should -Be 2
    }

    It 'refuses a different existing assignment before activating or linking' {
        $script:ExistingProfile.properties.esuProfile.assignedLicense = "$($script:LicenseId)-other"

        { . $script:ScriptPath @script:RunParameters | Out-Null } |
            Should -Throw '*1 machine*could not be activated and linked*'

        Should -Invoke Write-Error -Times 1 -Exactly -ParameterFilter {
            $ErrorAction -eq 'Continue' -and $Message -like '*already linked*'
        }
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly -ParameterFilter {
            $Method -in @('Patch', 'Put')
        }
    }

    It 'polls until an asynchronously accepted assignment is visible' {
        $script:LinkStatusCode = 202
        $script:PendingVerificationReads = 1

        { . $script:ScriptPath @script:RunParameters | Out-Null } | Should -Not -Throw

        $script:ProfileReadCount | Should -Be 3
        Should -Invoke Start-Sleep -Times 2 -Exactly
    }

    It 'reports a rejected profile update (HTTP <StatusCode>) without claiming success' -ForEach @(
        @{ StatusCode = 403 }
        @{ StatusCode = 500 }
    ) {
        $script:LinkStatusCode = $StatusCode
        $script:ExpectedLinkError = "*License profile update failed (HTTP $StatusCode)*"

        { . $script:ScriptPath @script:RunParameters | Out-Null } |
            Should -Throw '*1 machine*could not be activated and linked*'

        Should -Invoke Write-Error -Times 1 -Exactly -ParameterFilter {
            $ErrorAction -eq 'Continue' -and $Message -like $script:ExpectedLinkError
        }
        Should -Invoke Write-Host -Times 0 -Exactly
        $script:ProfileReadCount | Should -Be 1
    }

    It 'reports a verification failure even after the profile update was accepted' {
        $script:VerificationStatusCode = 500

        { . $script:ScriptPath @script:RunParameters | Out-Null } |
            Should -Throw '*1 machine*could not be activated and linked*'

        Should -Invoke Write-Error -Times 1 -Exactly -ParameterFilter {
            $ErrorAction -eq 'Continue' -and
            $Message -like '*License profile verification failed (HTTP 500)*'
        }
        Should -Invoke Write-Host -Times 0 -Exactly
        $script:ProfileUpdates | Should -HaveCount 1
        $script:ProfileReadCount | Should -Be 2
    }
}

AfterAll {
    Remove-Module EsuAuthentication -Force -ErrorAction SilentlyContinue
}
