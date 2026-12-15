---
title: Azure Arc Windows Server 2016 ESU Automation
description: Automate Windows Server 2016 Extended Security Update licenses for Azure Arc-enabled servers with interactive user or service principal authentication
ms.date: 2026-12-15
ms.topic: how-to
keywords:
  - azure arc
  - extended security updates
  - windows server 2016
  - powershell
  - azure rbac
---

## Azure Arc Windows Server 2016 ESU automation

These PowerShell scripts create, activate, assign, and delete Windows Server
2016 Extended Security Update (ESU) licenses for Azure Arc-enabled servers.
They use Azure Resource Manager directly and support either an interactive
Microsoft Entra user sign-in or a service principal.

> [!WARNING]
> Activating an ESU license authorizes paid ESU coverage. Review the target
> subscription, resource group, machine list, Azure region, and core count
> before running without `-WhatIf`.

## Solution flow

1. `esu_create_2016.ps1` validates each Arc machine and creates a deactivated
   `<machine-name>-ESU2016` license.
1. `esu_activate_and_link_2016.ps1` validates the Windows Server 2016 operating
   system, activates the matching license, and assigns it to the machine's
   `licenseProfiles/default` resource.
1. `esu_delete_2016.ps1` validates the license target and deletes one license.
   Any linked assignment must be removed before deletion.

The scripts use the Azure Resource Manager API version `2026-09-01` and do not
contain tenant, subscription, resource group, machine, or credential values.

## Prerequisites

* PowerShell 7
* `Az.Accounts`
* Azure Arc-enabled servers running Windows Server 2016
* Connected Machine agent 1.62 or newer
* An eligible ESU entitlement, such as Software Assurance, an eligible server
  subscription, or SPLA
* A user or service principal with the required Azure RBAC permissions

Install `Az.Accounts` if needed:

```powershell
Install-Module Az.Accounts -Scope CurrentUser
```

## Azure RBAC

These scripts use Azure control-plane actions only. They require no data
actions. Assign the permissions at the resource group that contains the Arc
machines and ESU licenses, or at a narrower scope where supported.

| Script | Required Azure RBAC actions |
|--------|-----------------------------|
| `esu_create_2016.ps1` | `Microsoft.HybridCompute/machines/read`, `Microsoft.HybridCompute/licenses/read`, `Microsoft.HybridCompute/licenses/write` |
| `esu_activate_and_link_2016.ps1` | All create actions, plus `Microsoft.HybridCompute/machines/licenseProfiles/read` and `Microsoft.HybridCompute/machines/licenseProfiles/write` |
| `esu_delete_2016.ps1` | `Microsoft.HybridCompute/licenses/read` and `Microsoft.HybridCompute/licenses/delete` |

The included
[`azure-arc-esu-2016-role.json`](azure-arc-esu-2016-role.json) defines the union
of these runtime permissions.

### Assign the example custom role

Creating or assigning the custom role requires Azure authorization-management
permissions that are separate from the runtime permissions above. An
administrator must have the equivalent of:

* `Microsoft.Authorization/roleDefinitions/write` to create the custom role
* `Microsoft.Authorization/roleAssignments/write` to assign it

Use a privileged role assignment workflow approved by your organization.
Replace the subscription placeholder in the example role definition before
creating it:

```powershell
$RoleDefinitionPath = '.\azure-arc-esu-2016-role.json'
$RoleDefinition = Get-Content $RoleDefinitionPath -Raw |
  ConvertFrom-Json
$RoleDefinition.AssignableScopes = @(
  '/subscriptions/<subscription-id>'
)
$RoleDefinition |
  ConvertTo-Json -Depth 10 |
  Set-Content $RoleDefinitionPath

New-AzRoleDefinition -InputFile $RoleDefinitionPath
```

Then assign `Azure Arc ESU 2016 Operator` to the user or service principal at
the target resource-group scope. Arc onboarding permissions such as
`Microsoft.HybridCompute/machines/write` are not required to run these scripts.
They are only relevant if the same identity also onboards or configures Arc
machines.

## Choose an authentication mode

All three scripts accept:

```powershell
-AuthenticationMode ServicePrincipal
```

or:

```powershell
-AuthenticationMode User
```

`ServicePrincipal` is the default for backward compatibility.

### Interactive user sign-in

Use `User` for an attended run. The script calls `Connect-AzAccount`, opens the
normal Microsoft Entra sign-in flow, and validates that the resulting tenant,
subscription, and Azure environment match the requested context.

```powershell
.\esu_create_2016.ps1 `
  -AuthenticationMode User `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -Region '<azure-region>'
```

The signed-in user must hold the runtime permissions listed above. Conditional
Access, multifactor authentication, and Privileged Identity Management
requirements apply to this mode.

### Service principal sign-in

Use `ServicePrincipal` for automation or a noninteractive operator workflow.
Supply a `PSCredential` whose username is the application or client ID and whose
secure password is the client secret:

```powershell
$Credential = Get-Credential

.\esu_create_2016.ps1 `
  -AuthenticationMode ServicePrincipal `
  -Credential $Credential `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -Region '<azure-region>'
```

If `-Credential` is omitted, the script securely prompts for the application
ID and client secret. Never commit client secrets, access tokens, exported
credentials, or credential files.

The service principal must exist in the supplied tenant and have the runtime
role assignment at the required scope.

## Prepare the machine list

Choose any filename and location for your server list. Copy the sanitized
example to your chosen path, then replace its values with one Azure Arc machine
resource name per line:

```powershell
Copy-Item .\2016machines.example.txt '<path-to-server-list.txt>'
```

Both the creation and activation scripts prompt for this path when
`-MachineListPath` is omitted. Enter an absolute or relative path to an existing
file. Blank input is rejected; no default filename is assumed.

For example, the file can contain:

```text
server2016-01
server2016-02
```

Machine names must match the Arc machine resource names, not display labels or
host names from another inventory system.

## Create deactivated licenses

Run a preview first. Omit `-MachineListPath`, `-LicenseEdition`,
`-LicenseCoreType`, and `-Processors` to be prompted for:

* Path to the server-list text file (required; no default)
* ESU license edition: `Standard` (default) or `Datacenter`
* License core type: `Virtual` (default) or `Physical`
* Licensed core count per license: defaults to 8 virtual cores or 16 physical cores

The script prompts once per run. Your selections apply to every license in
the machine list. Run separate batches when servers need different editions,
core types, or licensed core counts.

```powershell
.\esu_create_2016.ps1 `
  -AuthenticationMode User `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -Region '<azure-region>' `
  -WhatIf
```

To skip these prompts, supply the file path and all three license parameters.
`-LicenseCoreType` also accepts `vCore` and `pCore` for existing automation:

```powershell
.\esu_create_2016.ps1 `
  -AuthenticationMode User `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -Region '<azure-region>' `
  -MachineListPath '<path-to-server-list.txt>' `
  -LicenseEdition 'Standard' `
  -LicenseCoreType 'Virtual' `
  -Processors 8 `
  -WhatIf
```

Use `Datacenter` only when the selected licensing model permits it.
Virtual-core licenses must use `Standard` and require at least 8 cores.
Physical-core licenses require at least 16 cores. Core counts cannot exceed
10000 per license.

After reviewing the preview, remove `-WhatIf`. The script validates that each
machine exists, runs Windows Server 2016, and is in the selected region before
creating the deactivated license.

## Activate and link licenses

Preview with user authentication using the same server list as creation:

```powershell
.\esu_activate_and_link_2016.ps1 `
  -AuthenticationMode User `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -MachineListPath '<path-to-server-list.txt>' `
  -WhatIf
```

After review, remove `-WhatIf`. The script:

* Confirms the Arc machine is running Windows Server 2016
* Confirms the license target is Windows Server 2016
* Confirms the machine and license use the same Azure region
* Refuses to replace an existing assignment to a different license
* Activates the matching license
* Updates the machine license profile
* Polls for up to five minutes and verifies the final assignment

If linking fails after activation, the license remains activated. Resolve the
link promptly or deactivate the license to avoid unintended charges.

## Delete a license

Remove the machine assignment first. Then preview deletion:

```powershell
.\esu_delete_2016.ps1 `
  -AuthenticationMode User `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -MachineName 'server2016-01' `
  -WhatIf
```

Remove `-WhatIf` to perform the deletion. The script validates that the resource
is a Windows Server 2016 ESU license. It does not delete the Arc machine or
its license profile.

## Authentication and safety notes

* `-WhatIf` performs local input and parameter validation but makes no Azure
  calls. It cannot verify remote machines, licenses, assignments, or RBAC.
* Azure operations are scoped to the supplied subscription and resource group.
* Context validation requires the tenant, subscription, and Azure environment
  to match the values supplied to the script.
* Access tokens and client secrets are not written to disk by the scripts.
* Keep server lists private. Store them outside the repository or add their
  paths to [`.gitignore`](.gitignore). Only `2016machines.txt` is ignored by default.
* Review Azure Activity Log and Cost Management after activation as part of your
  production change process.

## References

* [Windows Server 2016 Extended Security Updates on Azure Arc-enabled servers](https://learn.microsoft.com/azure/azure-arc/servers/api-extended-security-updates?pivots=windows-server-2016)
* [License Windows Server 2016 for Extended Security Updates](https://learn.microsoft.com/azure/azure-arc/servers/license-extended-security-updates?pivots=windows-server-2016)
* [Prepare Windows Server 2016 Extended Security Updates](https://learn.microsoft.com/azure/azure-arc/servers/prepare-extended-security-updates?pivots=windows-server-2016)

## License

This project is licensed under the [MIT License](LICENSE).
