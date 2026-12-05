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

Everything is created in **one existing resource group** in your subscription (you choose both), in that
resource group's region. Terraform never creates or deletes resource groups, and nothing it deploys
needs rights outside that group (apart from registering resource providers once, below). The group may
hold other things too; Terraform only manages what it created.

There are three Terraform configurations, applied in this order:

| Folder | What it creates | Who runs it |
|---|---|---|
| `infra/bootstrap` | Terraform state storage, the Entra ID app registration (sign-in) and the GitHub Actions identity | You, once, as an admin |
| `infra/runners` | A small private VNet with self-hosted GitHub runners (no public IPs, egress via NAT) | The **Infrastructure** workflow |
| `infra` | The application platform (diagram above), peered to the runner VNet | The **Infrastructure** workflow, from the runners |

The application itself is not deployed by Terraform: `scripts/build_package.sh` builds `dist/app.zip` and
`scripts/deploy_app.sh` uploads it to private Blob Storage, points the web app at it and waits until
`/healthz` reports the new version. On start-up the app applies pending database migrations.

### 1. Bootstrap (once, from your machine)

Prerequisites: Terraform ≥ 1.7, Azure CLI (`az login`), the **existing resource group**, **Owner** on that
resource group, and in Entra ID the right to create app registrations and grant admin consent
(*Privileged Role Administrator* or *Global Administrator*, needed for the Microsoft Graph permission
given to the GitHub identity).

The bootstrap also registers the Azure resource providers the platform uses (Web, Network,
DBforPostgreSQL, KeyVault, …), which needs rights on the subscription. If you only have rights on the
resource group, ask a subscription admin to register them
(`az provider register --namespace Microsoft.Web`, and so on for each provider listed in
`infra/bootstrap/versions.tf`) and set `register_resource_providers = false`.

```bash
cp infra/bootstrap/terraform.tfvars.example infra/bootstrap/terraform.tfvars
#   set subscription_id, resource_group_name (the existing group) and
#   app_user_object_ids (users or a security group allowed to sign in)
terraform -chdir=infra/bootstrap init
terraform -chdir=infra/bootstrap apply
terraform -chdir=infra/bootstrap output -raw backend_config > infra/backend.hcl   # for local runs
terraform -chdir=infra/bootstrap output -raw github_variables_commands             # see step 2
```

The bootstrap's own state holds no secrets and can stay local (keep it safe, or migrate it into the state
account afterwards).

The GitHub identity gets *Contributor* on the resource group and may grant only three data roles there
(Storage Blob Data Contributor, Key Vault Secrets User/Officer). Because the identity itself lives in that
group, it carries a **read-only lock** so it can't add federated credentials to itself; the state account
has a delete lock. Contributor can't remove locks. To change the identity later, an Owner removes the
lock first (the bootstrap re-creates it).

### 2. Configure GitHub (once)

1. **Repository variables.** Run the `gh variable set …` commands printed above (or add them under
   *Settings → Secrets and variables → Actions → Variables*): `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`,
   `AZURE_SUBSCRIPTION_ID`, `RESOURCE_GROUP`, `TFSTATE_STORAGE_ACCOUNT`, `PROJECT`,
   `ENVIRONMENT_NAME`, `ENTRA_APP_CLIENT_ID`. None of these are secrets: Azure sign-in uses OIDC
   federation, so no Azure password or key is stored in GitHub.
2. **Secret `RUNNER_ADMIN_TOKEN`.** A fine-grained personal access token for this repository only with
   *Administration: Read and write*. It is used only to request short-lived runner registration tokens.
3. **Environment `production`** (*Settings → Environments*). Add yourself as a **required reviewer** and
   limit deployment branches to `main`. The Azure identity only trusts jobs running in this environment.
4. **Protect the self-hosted runners.** They sit inside the private network, so never let untrusted code
   run on them: keep the repository **private**, or at least set *Settings → Actions → General → Fork pull
   request workflows* to require approval for all outside collaborators. The workflows here never run
   self-hosted jobs for pull requests.

### 3. Run the workflows

* **Infrastructure** (`.github/workflows/infrastructure.yml`) – on push to `main` touching `infra/`, or run
  it manually (*Actions → Infrastructure → Run workflow*; untick *apply* for a plan only).
  1. `runners` (GitHub-hosted): plans/applies `infra/runners` and waits for the runners to come online.
  2. `platform` (on the private runners): plans/applies `infra`. Because it runs inside the network,
     Storage and Key Vault keep public access fully disabled.
  3. `app`: calls the app deployment workflow.

  The **first run must be an apply**: the private runners don't exist until it has run once.
* **Deploy app** (`.github/workflows/deploy-app.yml`) – on push to `main` touching `app/` or `scripts/`, or
  manually. It runs the tests and builds the package on a GitHub-hosted runner, then deploys it from a
  private runner. The version shown by `/healthz` is the commit it was built from.

Each job that uses the `production` environment waits for your approval.

**Rolling back the app:** re-run the *Deploy app* workflow for an earlier commit, or use the
`az webapp config appsettings set … WEBSITE_RUN_FROM_PACKAGE=…` command the deploy script prints when a
deployment fails (every package stays in the `app-packages` container). Database migrations are not
rolled back automatically.

### Deploying from your machine instead

Set `deployer_ip_addresses` to your public IP (`curl -s https://ifconfig.me`) so the Storage and Key
Vault firewalls let you in, then:

```bash
cd infra
cp terraform.tfvars.example terraform.tfvars   # subscription_id, resource_group_name, entra_app_client_id, deployer_ip_addresses
terraform init -backend-config=backend.hcl
terraform apply
cd ..
./scripts/build_package.sh && ./scripts/deploy_app.sh dist/app.zip <resource-group>
```

`deploy_app.sh` needs `az login` with *Storage Blob Data Contributor* on the storage account, and must be
able to reach the web app's private endpoint for its health check (from the VNet or a peered network;
otherwise set `SKIP_HEALTH_CHECK=1`).

### Terraform state

State is kept in the Azure Storage account created by `infra/bootstrap`, because it contains generated
secrets (database and jumpbox passwords). That account is encrypted (including infrastructure
encryption), geo-zone-redundant, **accepts Entra ID sign-in only** (shared keys disabled), keeps every
version of the state with 30-day soft delete, and carries a delete lock. Terraform takes a blob lease
while it runs, so two runs can't apply at the same time. The platform and runner stacks use separate
state files (`assetmgmt.tfstate`, `assetmgmt-runners.tfstate`). The GitHub identity already has access;
to let a colleague run Terraform, add their object ID to `state_admin_object_ids` in the bootstrap and
re-apply it. Role assignments take a minute or two to apply: if the first `terraform init` gets a 403,
wait and retry.

**Moving existing local state** (if you deployed before this change): run the bootstrap, then
`terraform -chdir=infra init -backend-config=backend.hcl -migrate-state`, and delete
`infra/terraform.tfstate*` once `terraform -chdir=infra plan` shows no unexpected changes. Earlier versions
created the resource group themselves; Terraform now only uses an existing one, so first release it from
the platform state without deleting it (`terraform -chdir=infra state rm azurerm_resource_group.main`)
and pass its name as `resource_group_name`.

## Use it

1. Azure portal → your resource group → `vm-assetmgmt-jump` → **Connect → Bastion**.
   User `azureadmin`; password: `terraform -chdir=infra output -raw jumpbox_admin_password`
   (also in Key Vault as `jumpbox-admin-password`).
2. On the jumpbox open Edge and browse to `terraform -chdir=infra output -raw web_app_url`.
3. Sign in with your work account. Your name appears at the top right, and the app records who uploaded
   each lease document and who last updated each rent entry.

### Who can sign in

Only the users and groups in `app_user_object_ids` in `infra/bootstrap` (assigned to the *Asset Management
(prod)* enterprise application). To add or remove people, change that list and re-apply the bootstrap, or manage **Users and groups** on
the enterprise application in the Entra admin center (using a security group means membership changes need
no Terraform run). Set `restrict_to_assigned_users = false` (bootstrap) to let anyone in your tenant in, or
`enable_entra_auth = false` (both stacks; in GitHub, leave `ENTRA_APP_CLIENT_ID` empty) to turn sign-in off. Sign-in is on by default, and the plan fails its
`someone_can_sign_in` check if sign-in is restricted but nobody is assigned.

For access from your office/VPN instead of the jumpbox, set `hub_vnet_id` (and `use_hub_gateway`) to
peer with your hub network; the private DNS zones are linked to the hub too. Terraform creates the
hub→spoke peering as well (set `manage_hub_peering = false` if your network team owns the hub), and
make sure on-premises DNS forwards `azurewebsites.net` to Azure DNS (e.g. via a Private DNS Resolver in
the hub). You can then set `enable_jumpbox = false`. Note that the Infrastructure workflow uses this
setting to peer with the runner VNet; to use a corporate hub as well, place the runners in (or peer
them with) that hub.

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
scripts/        build_package.sh – builds dist/app.zip; deploy_app.sh – uploads it and waits for /healthz
infra/          Terraform: network, DNS, PostgreSQL, Storage, Key Vault, App Service, Entra ID sign-in,
                Bastion/jumpbox; tests/ plans it against mocked providers (terraform test)
infra/bootstrap One-time: state storage, Entra app registration, GitHub OIDC identity
infra/runners   Private VNet with self-hosted GitHub Actions runners
.github/        ci.yml (tests, package, terraform fmt/validate/test, shellcheck),
                infrastructure.yml and deploy-app.yml (deployment)
```

## Notes and next steps

* **Sizing.** Defaults (P0v3 plan, Burstable B1ms PostgreSQL) suit a small portfolio; raise `app_service_sku`
  / `postgres_sku` and consider zone-redundant HA for production.
* **Roles.** Everyone who can sign in has full access. If some people should be read-only, the next step is
  app roles on the registration (e.g. *Viewer* / *Editor*) checked in the app.
