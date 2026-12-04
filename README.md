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
* **Microsoft Entra ID sign-in** – every page requires sign-in (App Service Authentication), limited to
  the users/groups you list. The app registration signs in with the web app's managed identity through a
  federated credential, so **there is no client secret** anywhere.
* **Log Analytics** – App Service HTTP/console/app/platform logs, PostgreSQL logs, Key Vault audit.

## Deploy

Prerequisites: Terraform ≥ 1.7, Azure CLI (`az login`), Python 3.12 + `zip`, and an account with
**Owner** (or Contributor + User Access Administrator) on the subscription, since Terraform creates role
assignments. With sign-in enabled it also needs to be able to **create app registrations** in Entra ID
(allowed for all users by default; otherwise the *Application Developer* role).

```bash
# 1. One time: create the Terraform state storage account
terraform -chdir=infra/bootstrap init
terraform -chdir=infra/bootstrap apply            # optional: -var 'allowed_ip_addresses=["<your IP>"]'
terraform -chdir=infra/bootstrap output -raw backend_config > infra/backend.hcl

# 2. Build the application package (code + migrations + Linux wheels) → dist/app.zip
./scripts/build_package.sh

# 3. Configure
cd infra
cp terraform.tfvars.example terraform.tfvars
#    set subscription_id, deployer_ip_addresses (curl -s https://ifconfig.me)
#    and app_user_object_ids (the Entra ID users or security group allowed to sign in)

# 4. Deploy infrastructure + application
terraform init -backend-config=backend.hcl
terraform apply
```

`terraform apply` uploads `dist/app.zip` to private Blob Storage and points the web app at it
(`WEBSITE_RUN_FROM_PACKAGE` with the managed identity). On start-up the app applies any pending
database migrations, then starts the web server. The package name is its content hash, so to
**deploy a code change** just rebuild and re-apply: `./scripts/build_package.sh && terraform -chdir=infra apply`.

**Why `deployer_ip_addresses`?** Terraform has to write the app package to Blob Storage and secrets to
Key Vault. Those two firewalls default to *deny* and allow only the listed IPs (plus the private
endpoints). If you run Terraform from inside the VNet (a self-hosted CI runner or the jumpbox), leave
the list empty and both services have public network access fully disabled. The web app and database
never have a public endpoint either way.

### Terraform state

State is kept in the Azure Storage account created by `infra/bootstrap`, because it contains generated
secrets (database and jumpbox passwords). That account is encrypted (including infrastructure
encryption), geo-zone-redundant, **accepts Entra ID sign-in only** (shared keys disabled), keeps every
version of the state with 30-day soft delete, and carries a delete lock. Terraform takes a blob lease
while it runs, so two people can't apply at the same time. To let a colleague or a CI identity run
Terraform, add their object ID to `state_admin_object_ids` in the bootstrap and re-apply it. The
bootstrap's own state holds no secrets and can stay local. Role assignments take a minute or two to
apply: if the first `terraform init` gets a 403, wait and retry.

**Moving existing local state** (if you deployed before this change): run step 1, then
`terraform -chdir=infra init -backend-config=backend.hcl -migrate-state`, answer `yes`, and delete
`infra/terraform.tfstate*` once `terraform -chdir=infra plan` shows no unexpected changes.

## Use it

1. Azure portal → resource group `rg-assetmgmt-prod` → `vm-assetmgmt-jump` → **Connect → Bastion**.
   User `azureadmin`; password: `terraform -chdir=infra output -raw jumpbox_admin_password`
   (also in Key Vault as `jumpbox-admin-password`).
2. On the jumpbox open Edge and browse to `terraform -chdir=infra output -raw web_app_url`.
3. Sign in with your work account. Your name appears at the top right, and the app records who uploaded
   each lease document and who last updated each rent entry.

### Who can sign in

Only the users and groups in `app_user_object_ids` (assigned to the *Asset Management (prod)* enterprise
application). To add or remove people, change that list and re-apply, or manage **Users and groups** on
the enterprise application in the Entra admin center (using a security group means membership changes need
no Terraform run). Set `restrict_to_assigned_users = false` to let anyone in your tenant in, or
`enable_entra_auth = false` to turn sign-in off. Sign-in is on by default, and the plan fails its
`someone_can_sign_in` check if sign-in is restricted but nobody is assigned.

For access from your office/VPN instead of the jumpbox, set `hub_vnet_id` (and `use_hub_gateway`) to
peer with your hub network; the private DNS zones are linked to the hub too. Create the reverse
hub→spoke peering in the hub, and make sure on-premises DNS forwards `azurewebsites.net` to Azure DNS
(e.g. via a Private DNS Resolver in the hub). You can then set `enable_jumpbox = false`.

## Run locally

```bash
cd app
python -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
python migrate.py                 # create/upgrade the local SQLite database
flask --app wsgi run --debug      # http://127.0.0.1:5000 — SQLite + ./uploads, no Azure needed
python -m pytest -q
```

There is no sign-in locally (that is done by App Service in Azure), so no user name is shown or recorded.

## Database changes (migrations)

The schema is managed with Alembic (via Flask-Migrate) in `app/migrations/`. Every start-up in Azure runs
`python migrate.py`, which applies pending migrations under a PostgreSQL advisory lock so that several
instances starting together don't collide. If a migration fails, the app does not start, so nothing runs
against a half-migrated schema. A database created by the first version of the app (before migrations)
is adopted automatically.

To change the schema:

```bash
cd app
# 1. edit assetmgmt/models.py
# 2. generate a migration and review it (rename columns by hand: autogenerate sees a drop + add)
flask --app wsgi db migrate --rev-id 0003 -m "describe the change"
# 3. apply locally and run the tests; test_migrations_match_models fails if models and migrations disagree
python migrate.py && python -m pytest -q
# 4. rebuild and deploy; the migration runs on start-up
```

Back up before destructive changes: PostgreSQL Flexible Server keeps automatic point-in-time backups
(`postgres_backup_retention_days`, 14 days by default).

| Setting | Purpose | Default |
|---|---|---|
| `DATABASE_URL` | PostgreSQL URL | local SQLite file |
| `AZURE_STORAGE_ACCOUNT_URL` / `AZURE_STORAGE_CONTAINER` | Blob storage for documents | local `uploads/` folder |
| `AZURE_CLIENT_ID` | User-assigned managed identity client ID | – |
| `SECRET_KEY` | Session/CSRF signing key | dev value |
| `MAX_UPLOAD_MB` | Upload size limit | 50 |

## Repository layout

```
app/            Flask application (models, valuation, routes, templates), migrations/, migrate.py, tests
scripts/        build_package.sh – builds dist/app.zip for App Service
infra/          Terraform: network, DNS, PostgreSQL, Storage, Key Vault, App Service, Entra ID sign-in,
                Bastion/jumpbox; tests/ plans it against mocked providers (terraform test)
infra/bootstrap One-time Terraform state storage account
.github/        CI: tests, package build, terraform fmt/validate/test
```

## Notes and next steps

* **Sizing.** Defaults (P0v3 plan, Burstable B1ms PostgreSQL) suit a small portfolio; raise `app_service_sku`
  / `postgres_sku` and consider zone-redundant HA for production.
* **Roles.** Everyone who can sign in has full access. If some people should be read-only, the next step is
  app roles on the registration (e.g. *Viewer* / *Editor*) checked in the app.
