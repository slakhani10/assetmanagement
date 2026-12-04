# Real Estate Asset Management Platform

A web application for managing commercial real estate: add a property by address, track every
suite's lease and rent, upload lease documents per suite, produce rent roll reports, and value
each property on an income (cap rate) basis. It runs on **Azure App Service, entirely inside a
private virtual network**, and is deployed with **Terraform**.

## What it does

| Feature | Where |
|---|---|
| **Add a property** by typing its address (optional name), plus annual property taxes paid | *+ Add property* |
| **Suites**: suite #, square feet, tenant, lease start/end, monthly rent, security deposit, leased/vacant | Property page → *+ Add suite* |
| **Rent tracking** per suite: monthly ledger of rent due vs. paid, partial payments, balance due | Suite page → *Rent ledger* |
| **Post monthly charges** for every leased suite in one click | Property page → *Post charges* |
| **Lease documents** per suite: leases, amendments, estoppels, SNDAs, COIs, etc. (PDF, Word, Excel, images, email) | Suite page → *Lease documents* |
| **Rent roll report** per property: suite, tenant, SF, lease dates, months remaining, monthly/annual rent, $/SF, % of rent, occupancy, valuation. Print/PDF or CSV | Property page → *Rent roll report* |
| **Portfolio** dashboard and portfolio-wide rent roll | Top navigation |

### Valuation

```
Gross annual rent        = Σ (monthly rent × 12) for leased suites   ← the rent roll
Maintenance & insurance  = 1% (editable)
NOI                      = Gross annual rent − property taxes − maintenance & insurance
Asset value              = NOI ÷ 8% cap rate (editable)
```

Each property lets you choose what the 1% maintenance & insurance is applied to:

* **% of gross annual rent** (default): `Value = (Rent − Taxes − 1% × Rent) ÷ 8%`
* **% of asset value** (the classic "1% rule"): value then sits on both sides of the equation and
  is solved directly: `Value = (Rent − Taxes) ÷ (8% + 1%)`

Example: $324,600 rent, $48,500 taxes → NOI $272,854 → **$3,410,675** at an 8% cap (gross-rent basis).

## Azure architecture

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
* **Log Analytics** – App Service HTTP/console/app/platform logs, PostgreSQL logs, Key Vault audit.

## Deploy

Prerequisites: Terraform ≥ 1.6, Azure CLI (`az login`), Python 3.12 + `zip`, and an account with
**Owner** (or Contributor + User Access Administrator) on the subscription — Terraform creates role assignments.

```bash
# 1. Build the application package (code + Linux wheels) → dist/app.zip
./scripts/build_package.sh

# 2. Configure
cd infra
cp terraform.tfvars.example terraform.tfvars
#    set subscription_id, and deployer_ip_addresses to your public IP (curl -s https://ifconfig.me)

# 3. Deploy infrastructure + application
terraform init
terraform apply
```

`terraform apply` uploads `dist/app.zip` to private Blob Storage and points the web app at it
(`WEBSITE_RUN_FROM_PACKAGE` with the managed identity). The package name is its content hash, so to
**deploy a code change** just rebuild and re-apply: `./scripts/build_package.sh && terraform -chdir=infra apply`.

**Why `deployer_ip_addresses`?** Terraform has to write the app package to Blob Storage and secrets to
Key Vault. Those two firewalls default to *deny* and allow only the listed IPs (plus the private
endpoints). If you run Terraform from inside the VNet (a self-hosted CI runner or the jumpbox), leave
the list empty and both services have public network access fully disabled. The web app and database
never have a public endpoint either way.

## Use it

1. Azure portal → resource group `rg-assetmgmt-prod` → `vm-assetmgmt-jump` → **Connect → Bastion**.
   User `azureadmin`; password: `terraform -chdir=infra output -raw jumpbox_admin_password`
   (also in Key Vault as `jumpbox-admin-password`).
2. On the jumpbox open Edge and browse to `terraform -chdir=infra output -raw web_app_url`.

For access from your office/VPN instead of the jumpbox, set `hub_vnet_id` (and `use_hub_gateway`) to
peer with your hub network; the private DNS zones are linked to the hub too. Create the reverse
hub→spoke peering in the hub, and make sure on-premises DNS forwards `azurewebsites.net` to Azure DNS
(e.g. via a Private DNS Resolver in the hub). You can then set `enable_jumpbox = false`.

## Run locally

```bash
cd app
python -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
flask --app wsgi run --debug      # http://127.0.0.1:5000 — SQLite + ./uploads, no Azure needed
python -m pytest -q
```

| Setting | Purpose | Default |
|---|---|---|
| `DATABASE_URL` | PostgreSQL URL | local SQLite file |
| `AZURE_STORAGE_ACCOUNT_URL` / `AZURE_STORAGE_CONTAINER` | Blob storage for documents | local `uploads/` folder |
| `AZURE_CLIENT_ID` | User-assigned managed identity client ID | – |
| `SECRET_KEY` | Session/CSRF signing key | dev value |
| `MAX_UPLOAD_MB` | Upload size limit | 50 |

## Repository layout

```
app/            Flask application (models, valuation, routes, templates) + tests
scripts/        build_package.sh – builds dist/app.zip for App Service
infra/          Terraform: network, DNS, PostgreSQL, Storage, Key Vault, App Service, Bastion/jumpbox
.github/        CI: tests, package build, terraform fmt/validate
```

## Notes and next steps

* **Sign-in.** The site is only reachable from inside the network, but anyone on that network can use it.
  For per-user sign-in, turn on App Service Authentication (Easy Auth) with Microsoft Entra ID
  (`auth_settings_v2` on the web app) — it needs an app registration in your tenant.
* **Schema changes.** Tables are created on startup (`db.create_all()`); add Alembic/Flask-Migrate before
  changing existing columns in production.
* **Sizing.** Defaults (P0v3 plan, Burstable B1ms PostgreSQL) suit a small portfolio; raise `app_service_sku`
  / `postgres_sku` and consider zone-redundant HA for production.
* **State.** Store Terraform state in a remote backend (see the commented block in `infra/versions.tf`) — it
  contains the generated database and jumpbox passwords.
