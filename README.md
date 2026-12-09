---
title: Azure Arc Windows Server 2016 ESU Automation
description: Create, activate, link, and delete Windows Server 2016 Extended Security Update licenses for Azure Arc-enabled servers
author: nd4ever
ms.date: 2026-12-09
ms.topic: how-to
keywords:
  - azure arc
  - extended security updates
  - windows server 2016
  - powershell
---

## Azure Arc Windows Server 2016 ESU automation

Use these PowerShell scripts to manage Windows Server 2016 Extended Security
Update (ESU) licenses for Azure Arc-enabled servers in Azure.

> [!WARNING]
> Activating an ESU license authorizes paid ESU coverage. Review the selected
> machines and billing implications before running without `-WhatIf`.

## Scripts

| Script | Purpose |
|--------|---------|
| `esu_create_2016.ps1` | Create deactivated ESU licenses for the machines in a text file |
| `esu_activate_and_link_2016.ps1` | Activate each license and link it to its matching Arc machine |
| `esu_delete_2016.ps1` | Delete one Windows Server 2016 ESU license after validation |

## Prerequisites

* PowerShell 7
* The `Az.Accounts` module
* Azure Arc-enabled servers running Windows Server 2016
* A Microsoft Entra service principal with the required permissions
* Eligible Software Assurance, an eligible server subscription, or SPLA
* Connected Machine agent 1.62 or newer for license linking

The service principal needs permissions to read the Arc machines and manage
their ESU licenses and license profiles. An example custom role definition is
provided in `azure-arc-esu-2016-role.json`.

Install `Az.Accounts` if needed:

```powershell
Install-Module Az.Accounts -Scope CurrentUser
```

## Prepare the machine list

Copy the provided example to `2016machines.txt` and replace the example values
with one Azure Arc machine resource name per line:

```powershell
Copy-Item .\2016machines.example.txt .\2016machines.txt
```

The `2016machines.txt` file is ignored by Git so real machine names are not
published accidentally.

## Create licenses

Preview the operation:

```powershell
.\esu_create_2016.ps1 `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -Region '<azure-region>' `
  -LicenseEdition 'Standard' `
  -LicenseCoreType 'vCore' `
  -Processors 8 `
  -WhatIf
```

Run the operation after reviewing the preview:

```powershell
.\esu_create_2016.ps1 -SubscriptionId '<subscription-id>'
```

The script prompts securely for omitted values and the service principal
client secret.

## Activate and link licenses

Preview activation and linking:

```powershell
.\esu_activate_and_link_2016.ps1 `
  -SubscriptionId '<subscription-id>' `
  -TenantId '<tenant-id>' `
  -ResourceGroup '<resource-group>' `
  -WhatIf
```

Run activation and linking after reviewing the preview:

```powershell
.\esu_activate_and_link_2016.ps1 -SubscriptionId '<subscription-id>'
```

The script validates the server operating system, license target, and Azure
region. If linking fails after activation, the license remains activated.
Retry linking promptly or deactivate the license to avoid unwanted billing.

## Delete a license

Preview deletion:

```powershell
.\esu_delete_2016.ps1 `
  -SubscriptionId '<subscription-id>' `
  -MachineName 'server2016-01' `
  -WhatIf
```

Run deletion only after the machine has been unlinked:

```powershell
.\esu_delete_2016.ps1 `
  -SubscriptionId '<subscription-id>' `
  -MachineName 'server2016-01'
```

## Authentication and safety

The scripts accept an optional `PSCredential` value. If it is omitted, the
scripts prompt for the service principal application ID and client secret.
Do not store client secrets in this repository.

The scripts use `-WhatIf` where possible. `-WhatIf` performs validation without
making Azure API calls.

## References

* [Windows Server 2016 Extended Security Updates on Azure Arc-enabled servers](https://learn.microsoft.com/azure/azure-arc/servers/api-extended-security-updates?pivots=windows-server-2016)
* [License Windows Server 2016 for Extended Security Updates](https://learn.microsoft.com/azure/azure-arc/servers/license-extended-security-updates?pivots=windows-server-2016)
* [Prepare Windows Server 2016 Extended Security Updates](https://learn.microsoft.com/azure/azure-arc/servers/prepare-extended-security-updates?pivots=windows-server-2016)

## License

This project is licensed under the [MIT License](LICENSE).
