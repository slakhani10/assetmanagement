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

Terraform (azurerm provider 5.x) and GitHub Actions workflows deploy the app into an **existing**
resource group. Nothing has a public endpoint: the site, database, storage and Key Vault are reachable
only inside the private network.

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

> 📐 **Details:** see [`docs/architecture.md`](docs/architecture.md): components, request flow, allowed
> and blocked traffic paths, the address plan, the deployment flow and the private runner design.

## What you provide

* An **Azure subscription** and an **existing resource group** in it. Everything is created in that group
  and its region. Terraform never creates or deletes resource groups; the group may hold other things.
* A **GitHub repository** (this one) with Actions enabled.
* The **people who may sign in**: Entra ID users or (easier) a security group.

## GitHub Actions setup

Workflows:
[`deploy-runner.yml`](.github/workflows/deploy-runner.yml),
[`deploy-platform.yml`](.github/workflows/deploy-platform.yml),
[`deploy-app.yml`](.github/workflows/deploy-app.yml).

* **Pull requests**: offline checks only. Terraform `fmt -check`, `validate` and `terraform test`
  (mocked providers) for the roots a PR touches; `pytest`, `shellcheck` and a package build for the app.
  No Azure access, and nothing runs on the self-hosted runners.
* **Pushes and merges** to `main` deploy **nothing**.
* **Run workflow** (manual), with the resource group and an `action`:
  * `action=plan` stops after the plan (shown in the run summary). Runs in the `azure-preview` environment.
  * `action=apply` applies the **exact saved plan** after approval on the `azure-production` environment.
  * `action=destroy` plans and applies a destroy through the same approval gate.
* The saved plan is kept in the private state storage account (not as a workflow artifact, because a plan
  contains state such as generated passwords) and deleted after apply.
* State is stored per resource group (`<rg>.tfstate`, `<rg>-runner.tfstate`) in Azure Storage, with
  Entra ID auth and blob-lease locking.

Order: **bootstrap** (once, by hand) → **Deploy private GitHub runner** → **Deploy platform** →
**Deploy application**.

### 1. Bootstrap: identity with OIDC federation, state storage, sign-in app (once)

[`bootstrap/`](bootstrap) is a Terraform root you apply once from your machine. In the existing resource
group it creates:

* the **Terraform state storage** account: Entra ID only (shared keys disabled), versioned, 30-day soft
  delete, delete lock;
* the **GitHub Actions identity**: a user-assigned managed identity with federated credentials for the
  `azure-preview` and `azure-production` environments of this repository (no secrets), **Contributor** on
  the resource group, and **Role Based Access Control Administrator** limited by a condition to the three
  data roles the platform assigns (Storage Blob Data Contributor, Key Vault Secrets User/Officer). A
  read-only lock stops it from adding federated credentials to itself;
* the **Entra ID app registration** for sign-in, and who may sign in.

Prerequisites: Terraform ≥ 1.7, Azure CLI (`az login`), **Owner** on the resource group, and in Entra ID
the right to create app registrations and grant admin consent (*Privileged Role Administrator* or
*Global Administrator*).

```bash
cp bootstrap/terraform.tfvars.example bootstrap/terraform.tfvars
#   set subscription_id, resource_group_name and app_user_object_ids
terraform -chdir=bootstrap init
terraform -chdir=bootstrap apply
terraform -chdir=bootstrap output -raw github_setup_commands   # step 3
```

The bootstrap's own state holds no secrets and can stay local (keep it safe).

### 2. One-time subscription prerequisites

The bootstrap registers the resource providers the platform needs (Web, Network, DBforPostgreSQL,
KeyVault, …), which needs rights on the **subscription**. The workflows run with
`resource_provider_registrations = "none"`, because an identity scoped to a resource group cannot
register providers. If you only have rights on the resource group, ask a subscription admin to run:

```bash
for ns in Microsoft.Web Microsoft.Network Microsoft.DBforPostgreSQL Microsoft.KeyVault Microsoft.Storage \
          Microsoft.Compute Microsoft.ManagedIdentity Microsoft.OperationalInsights Microsoft.Insights \
          Microsoft.DevTestLab; do
  az provider register -n $ns
done
```

and set `register_resource_providers = false` in the bootstrap.

### 3. Configure GitHub

* **Secrets**: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, and `RUNNER_ADMIN_TOKEN`
  (see [Private GitHub runner](#private-github-runner-deploy-first)).
* **Variables**: `TFSTATE_RESOURCE_GROUP`, `TFSTATE_STORAGE_ACCOUNT`, `TFSTATE_CONTAINER` (optional, default
  `tfstate`), `ENTRA_APP_CLIENT_ID` (empty = no sign-in), and optionally `PROJECT` / `ENVIRONMENT_NAME`
  (default `assetmgmt` / `prod`).
* **Environments**: `azure-preview` and `azure-production`. Add **required reviewers** on
  `azure-production` and limit it to the `main` branch.

`terraform -chdir=bootstrap output -raw github_setup_commands` prints the `gh secret set` /
`gh variable set` commands for everything except `RUNNER_ADMIN_TOKEN`.

> ⚠️ Self-hosted runners execute workflow code inside your network. Keep this repository **private**, or
> require approval for workflows from fork pull requests (Settings → Actions → General). Pull-request
> jobs here stay on GitHub-hosted runners; only manual runs target the self-hosted runners.

## Private GitHub runner (deploy first)

[`runner/`](runner) is a separate Terraform root, deployed by
[`deploy-runner.yml`](.github/workflows/deploy-runner.yml) from GitHub-hosted runners. It creates
self-hosted runner VMs in a private vNet in the **same resource group**. The platform and application
jobs run on them, because Key Vault, Storage and the web app accept traffic only from inside the network.

| Workflow input | Default | Notes |
|---|---|---|
| `resource_group` | — | The existing resource group |
| `runner_count` | `2` | Runner VMs `vm-<project>-runner-1`, `-2`, …; each runs one job at a time |
| `runner_size` | `Standard_B2s` | Needs Gen2 / Trusted Launch support |
| `action` | `plan` | `apply` deploys and registers the runners; `destroy` deletes the VMs and unregisters them |

* No public IP, and an NSG that denies all inbound traffic. Outbound through a NAT gateway.
* Trusted Launch, platform-managed patching, password login disabled; the runner service runs as an
  unprivileged user. The VMs have **no Azure identity or roles**.
* **Registration token never stored.** Terraform only stages the runner software. The workflow asks
  GitHub for a 1-hour registration token and registers each VM through `az vm run-command`.
* Runners are labelled with the **resource group name**; jobs target `[self-hosted, <resource group>]`.

**Setup**: add the secret **`RUNNER_ADMIN_TOKEN`**, a fine-grained personal access token for this
repository with **Administration: Read and write**. It is only used to request registration tokens and to
unregister runners on destroy. Then run **Actions → Deploy private GitHub runner** with `action = apply`;
the run waits until every runner shows **online**.

## Deploy platform

[`terraform/`](terraform) is the platform root, deployed by
[`deploy-platform.yml`](.github/workflows/deploy-platform.yml) **on the private runners**. Inputs:
`resource_group` and `action` (`plan` / `apply` / `destroy`). It peers the platform vNet with the runner
vNet and links the private DNS zones to it, so Storage and Key Vault keep public network access fully
disabled.

## Deploy application

[`deploy-app.yml`](.github/workflows/deploy-app.yml) tests and builds the package
(`scripts/build_package.sh`) on a GitHub-hosted runner, then, after approval on `azure-production`,
deploys it from a private runner with `scripts/deploy_app.sh`. That script uploads the package to private
Blob Storage, points the web app at it and waits until `/healthz` reports the new commit. On start-up the
app applies pending database migrations.

**Rolling back:** run *Deploy application* on an earlier commit or tag (the *Use workflow from* picker), or
use the `az webapp config appsettings set … WEBSITE_RUN_FROM_PACKAGE=…` command the script prints when a
deployment fails (every package stays in the `app-packages` container). Database migrations are not rolled
back automatically.

## Use it

1. Azure portal → your resource group → `vm-assetmgmt-jump` → **Connect → Bastion**.
   User `azureadmin`; the password is in Key Vault as `jumpbox-admin-password`.
2. On the jumpbox open Edge and browse to the web app URL (in the *Deploy application* run summary).
3. Sign in with your work account. Your name appears at the top right, and the app records who uploaded
   each lease document and who last updated each rent entry.

### Who can sign in

Only the users and groups in `app_user_object_ids` in `bootstrap/` (assigned to the *Asset Management
(prod)* enterprise application). To add or remove people, change that list and re-apply the bootstrap, or
manage **Users and groups** on the enterprise application in the Entra admin center (with a security group,
membership changes need no Terraform run). Set `restrict_to_assigned_users = false` (bootstrap) to let
anyone in your tenant in, or leave the `ENTRA_APP_CLIENT_ID` variable empty to turn sign-in off. The
bootstrap plan fails its `someone_can_sign_in` check if sign-in is restricted but nobody is assigned.

For access from your office/VPN instead of the jumpbox, peer a hub network (`hub_vnet_id`,
`use_hub_gateway`, `manage_hub_peering`) and forward `azurewebsites.net` to Azure DNS. The *Deploy
platform* workflow uses `hub_vnet_id` for the runner vNet; to use a corporate hub as well, place the
runners in (or peer them with) that hub.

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
app/                            # Flask application
  assetmgmt/                    # models, valuation, routes, templates, storage
  migrations/  migrate.py       # Alembic migrations, applied on start-up under an advisory lock
  tests/
scripts/
  build_package.sh              # builds dist/app.zip (code + migrations + Linux wheels)
  deploy_app.sh                 # uploads it, switches the web app, waits for /healthz
bootstrap/                      # separate Terraform root, applied once by hand
  state.tf  github.tf  entra.tf # state storage, GitHub OIDC identity + scoped roles, sign-in app
  tests/                        # offline `terraform test` suite (mocked providers)
runner/                         # separate Terraform root: private GitHub runner
  main.tf                       # runner vNet, NSG, NAT gateway, VMs (Trusted Launch)
  cloud-init.yaml               # installs Azure CLI + Terraform, stages the runner
  scripts/register-runner.sh    # run on the VM via az vm run-command
  tests/
terraform/                      # platform root
  network.tf  dns.tf            # vNet, subnets, NSGs, NAT gateway, peering, private DNS zones
  webapp.tf  auth.tf            # App Service (private), Entra ID sign-in
  postgres.tf  storage.tf  keyvault.tf  jumpbox.tf
  tests/
  .terraform.lock.hcl           # pinned provider versions (also in bootstrap/ and runner/)
docs/architecture.md            # architecture, traffic paths, address plan, deployment flow
.github/workflows/deploy-runner.yml
.github/workflows/deploy-platform.yml
.github/workflows/deploy-app.yml
```

## Local usage (Terraform by hand)

```bash
terraform -chdir=bootstrap output -raw backend_config > terraform/backend.hcl
cd terraform
cp terraform.tfvars.example terraform.tfvars   # subscription_id, resource_group_name, entra_app_client_id,
                                               # deployer_ip_addresses (your IP: curl -s https://ifconfig.me)
az login
terraform init -backend-config=backend.hcl
terraform plan -out tfplan
terraform apply tfplan
cd ..
./scripts/build_package.sh && ./scripts/deploy_app.sh dist/app.zip <resource-group>
```

`deployer_ip_addresses` opens the Storage and Key Vault firewalls to your IP; the workflows leave it
empty. `deploy_app.sh` needs *Storage Blob Data Contributor* on the storage account and a network path to
the web app's private endpoint for its health check (otherwise set `SKIP_HEALTH_CHECK=1`).

The committed lock files have provider hashes for `linux_amd64`, the platform the GitHub runners use. On
macOS or Windows, add yours first:

```bash
terraform providers lock -platform=linux_amd64 -platform=darwin_arm64 -platform=windows_amd64
```

## Notes and next steps

* **Sizing.** Defaults (P0v3 plan, Burstable B1ms PostgreSQL) suit a small portfolio; raise `app_service_sku`
  / `postgres_sku` and consider zone-redundant HA for production.
* **Roles.** Everyone who can sign in has full access. If some people should be read-only, the next step is
  app roles on the registration (e.g. *Viewer* / *Editor*) checked in the app.
