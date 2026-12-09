# Architecture & security

This page describes what the three Terraform roots create, how traffic flows, and how deployments
reach the private resources. The [README](../README.md) covers setup and use.

## Architecture overview

```
                         ┌──────────────────────── VNet 10.40.0.0/16 (no inbound public access) ──────────────────────────┐
  You ── Azure portal ──▶│ AzureBastionSubnet ──RDP──▶ snet-jumpbox: Windows VM (Edge)                                  │
  (or hub VPN/ER peering)│                                   │ https://app-…azurewebsites.net → private IP                 │
                         │                                   ▼                                                              │
                         │ snet-private-endpoints:  [PE: Web App]   [PE: Blob Storage]   [PE: Key Vault]                    │
                         │                              │                 ▲                   ▲                             │
                         │                         App Service (Linux, Python 3.12)          │ Key Vault references        │
                         │                              │ VNet integration, route-all ───────┘ managed identity           │
                         │ snet-app-integration ────────┴──▶ snet-postgres: PostgreSQL Flexible Server (VNet-injected)      │
                         │        │                                                                                         │
                         │        └──▶ NAT gateway (egress-only public IP)                                                  │
                         └──────────────────────────────────────────────────────────────────────────────────────────────────┘
  Private DNS zones: privatelink.azurewebsites.net · privatelink.blob.core.windows.net · privatelink.vaultcore.azure.net · *.private.postgres.database.azure.com
```

Everything is created in **one existing resource group**, in that group's region:

| Terraform root | Creates | Deployed by |
|---|---|---|
| [`bootstrap/`](../bootstrap) | Terraform state storage, GitHub Actions identity (OIDC), Entra ID app registration for sign-in | You, once, from your machine |
| [`runner/`](../runner) | Private vNet with self-hosted GitHub runner VMs | *Deploy private GitHub runner* (GitHub-hosted runners) |
| [`terraform/`](../terraform) | The platform: App Service, PostgreSQL, Storage, Key Vault, private endpoints, Bastion | *Deploy platform* (private runners) |

## Platform components

* **Web App** – `public_network_access_enabled = false`; only reachable through its private endpoint.
  HTTPS-only, TLS 1.2+, FTP and basic-auth publishing disabled.
* **PostgreSQL Flexible Server** – VNet-injected into a delegated subnet, public access disabled; NSG only
  allows 5432 from the app (and jumpbox) subnets.
* **Blob Storage** (lease documents + app package) – private endpoint, **shared keys disabled**, anonymous
  access disabled, versioning + 30-day soft delete. The app authenticates with its **user-assigned managed identity**.
* **Key Vault** – RBAC mode, purge protection, private endpoint. Holds the database URL and Flask secret key,
  surfaced to the app as Key Vault references (no secrets in app settings).
* **NAT gateway** – the only internet path, outbound only.
* **Bastion + Windows jumpbox** (optional, on by default) – no public IP on the VM; auto-shutdown at 19:00.
* **Microsoft Entra ID sign-in** – every page requires sign-in (App Service Authentication), limited to
  the users/groups you list. The app registration signs in with the web app's managed identity through a
  federated credential, so **there is no client secret** anywhere.
* **Log Analytics** – App Service HTTP/console/app/platform logs, PostgreSQL logs, Key Vault audit.

## 1. End-user request flow

```
User ─▶ Bastion (Azure portal, TLS) ─▶ jumpbox (Edge) ─▶ private DNS: app-…azurewebsites.net → 10.40.2.x
     ─▶ Web App private endpoint ─▶ App Service Authentication (Entra ID sign-in, assigned users only)
     ─▶ Flask app (gunicorn) ─▶ PostgreSQL (VNet-injected, 5432)
                             ─▶ Blob Storage private endpoint (lease documents, managed identity)
                             ─▶ Key Vault private endpoint (database URL, secret key as Key Vault references)
```

With `hub_vnet_id` set, users on a peered hub/VPN reach the same private endpoint instead of the jumpbox.

## 2. Allowed vs. blocked traffic paths

| Path | Result | Enforced by |
|---|---|---|
| Internet → web app | ❌ blocked | `public_network_access_enabled = false`; private endpoint only |
| Internet → PostgreSQL / Storage / Key Vault | ❌ blocked | no public endpoint (VNet injection / private endpoints, public access disabled) |
| Internet → runner VMs, jumpbox | ❌ blocked | no public IPs; NSGs deny all inbound |
| Jumpbox / peered vNets → web app (443) | ✅ allowed | `nsg-…-private-endpoints`: 443 from `VirtualNetwork` |
| App → PostgreSQL (5432) | ✅ allowed | `nsg-…-postgres`: 5432 from the app integration (and jumpbox) subnets only |
| Other vNet traffic → PostgreSQL | ❌ blocked | `nsg-…-postgres`: deny other `VirtualNetwork` inbound |
| Bastion → jumpbox (RDP) | ✅ allowed | `nsg-…-jumpbox`: 3389 from the Bastion subnet only |
| App / runners → Internet | ✅ outbound only | NAT gateways (egress-only public IPs) |

## 3. Network address plan (defaults)

| vNet / subnet | CIDR | Contents |
|---|---|---|
| `vnet-<project>-<env>` | `10.40.0.0/16` | platform |
| `snet-app-integration` | `10.40.1.0/24` | App Service VNet integration (route-all) → NAT gateway |
| `snet-private-endpoints` | `10.40.2.0/24` | web app, blob and Key Vault private endpoints |
| `snet-postgres` | `10.40.3.0/24` | PostgreSQL Flexible Server (delegated) |
| `snet-jumpbox` | `10.40.4.0/24` | Windows jumpbox (optional) |
| `AzureBastionSubnet` | `10.40.5.0/26` | Azure Bastion (optional) |
| `vnet-<project>-<env>-runners` | `10.50.0.0/24` | private GitHub runners, peered with the platform vNet |
| `snet-runners` | `10.50.0.0/26` | runner VMs; NSG denies all inbound; egress via its own NAT gateway |

The private DNS zones (`privatelink.azurewebsites.net`, `privatelink.blob.core.windows.net`,
`privatelink.vaultcore.azure.net`, `*.private.postgres.database.azure.com`) are linked to the platform
vNet and to the runner (or hub) vNet.

## 4. Deployment & operations flow

```
 pull request ──▶ lint jobs only (fmt, validate, terraform test, pytest, shellcheck) ── no Azure access

 Run workflow (manual, resource_group + action):

 Deploy private GitHub runner   GitHub-hosted:  lint ─▶ plan [azure-preview] ─▶ apply [azure-production, approval]
                                                                               └▶ register VMs via az vm run-command
 Deploy platform                private runner: lint ─▶ plan [azure-preview] ─▶ apply [azure-production, approval]
 Deploy application             GitHub-hosted:  test & build ─▶ private runner: deploy [azure-production, approval]
                                                                                  └▶ wait for /healthz = commit
```

* Every job signs in to Azure with **GitHub OIDC** (a user-assigned managed identity with federated
  credentials for the `azure-preview` and `azure-production` environments). No Azure secret is stored.
* The identity has **Contributor** and a **condition-limited RBAC Administrator** role on the resource
  group only, plus a read-only lock on itself so it cannot add federated credentials.
* **Apply uses the exact saved plan.** The plan is stored in the private, Entra ID-only state storage
  account (not as a workflow artifact, because a plan contains state including generated passwords) and
  deleted after apply.
* State per resource group: `<rg>.tfstate` (platform) and `<rg>-runner.tfstate` (runners), with blob-lease
  locking, versioning and a delete lock on the account.

## 5. Private GitHub runner

```
vnet-<project>-<env>-runners 10.50.0.0/24 ──peering (created by Deploy platform)──▶ vnet-<project>-<env>
└─ snet-runners 10.50.0.0/26                                                       ├─ web app PE (443)
   NSG: deny ALL inbound                                                           ├─ blob PE (443)
   egress: NAT gateway (fixed public IP)                                           └─ Key Vault PE (443)
   vm-<project>-runner-1 … Ubuntu 24.04, no public IP, Trusted Launch, no Azure identity
```

* Terraform only stages the runner software (cloud-init). The workflow requests a **1-hour registration
  token** and registers each VM through `az vm run-command` (`runner/scripts/register-runner.sh`), so the
  token is never in Terraform state, the saved plan or the VM model.
* Runners carry the **resource group name** as a label; the platform and application jobs run on
  `[self-hosted, <resource group>]`.
* The VMs have no Azure identity or roles; jobs sign in with the same GitHub OIDC identity as on
  GitHub-hosted runners.
