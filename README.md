# Agnes Infrastructure Template

Template for deploying [Agnes](https://github.com/keboola/agnes-the-ai-analyst) — an open-source AI Data Analyst platform — into your own GCP project.

**Use this template to create your own private deployment repo:**

```bash
gh repo create <your-org>/agnes-infra --template keboola/agnes-infra-template --private
```

Then follow the steps below.

---

## Prerequisites

- **GCP project** with billing enabled (you own it, you pay)
- **`gcloud` CLI** authenticated as Owner of that project
- **`terraform`** ≥ 1.5
- **GitHub account** (for private repo + Actions)
- A **Google Workspace organization** behind the project (the first admin signs in with an Internal Google OAuth client), and `seed_admin_email` set to a user's primary email in it
- The project's **auto-mode `default` VPC network** (with a subnet in the chosen region; the module sets no explicit subnetwork) (the module attaches VMs and firewall rules to `default`)
- **Cloud Logging API** enabled (on by default in new projects; the VMs ship container logs to Cloud Logging)

## Step 1 — Bootstrap GCP

Download and run the bootstrap script from the public Agnes repo:

```bash
curl -fsSL https://raw.githubusercontent.com/keboola/agnes-the-ai-analyst/main/scripts/bootstrap-gcp.sh -o bootstrap-gcp.sh
chmod +x bootstrap-gcp.sh
./bootstrap-gcp.sh <YOUR_GCP_PROJECT_ID>
```

This creates:
- Service Account `agnes-deploy@<project>.iam.gserviceaccount.com` with Terraform-scoped roles
- GCS bucket `agnes-<project>-tfstate` with versioning
- Enables required APIs (compute, iam, iamcredentials, secretmanager, cloudresourcemanager, storage, monitoring)
- **Generates a SA JSON key** — you'll need this in Step 3.

## Step 2 — Create secrets

Copy `terraform/terraform.tfvars.example` → `terraform/terraform.tfvars` now; the settings below go into it.

### Agnes image access

The published image `ghcr.io/keboola/agnes-the-ai-analyst` is private, and the VMs authenticate only to Google Artifact Registry. Set `image_repo` to an Artifact Registry repository that holds the Agnes image (ask Keboola for a mirror you may read, or mirror it into your own project). After the first apply creates the VM service account (`terraform output -raw vm_service_account`), grant it `roles/artifactregistry.reader` on that repository (the repository must hold every tag the VMs use: `stable` for prod and `dev` for the example dev VM; set `dev_instances = []` if you mirror only `stable`); until then the VMs cannot pull the image, so reboot them after the grant (the clean reboot in the Step 6 recovery) to retry.

### Keboola token (if data_source = keboola)

```bash
echo -n "<YOUR_KEBOOLA_STORAGE_TOKEN>" | gcloud secrets create keboola-storage-token \
    --data-file=- --replication-policy=automatic --project=<YOUR_GCP_PROJECT_ID>
```

### Google sign-in for the first admin

The VM creates the admin `seed_admin_email` at startup without a password, and `POST /auth/bootstrap` is locked once that admin exists, so the first admin signs in with Google. Set it up before the first apply, so the first boot already has the client:

1. Plan for HTTPS: pick the hostname and set `prod_instance.domain` with `tls_mode = "caddy"`. Google does not accept a plain-HTTP redirect to a public IP. The A-record comes after the first apply, once `prod_ip` exists (Step 5). If a dev VM should also allow sign-in, give it its own `domain` and `tls_mode = "caddy"` now, before its first apply.
2. In the Google Cloud console create an OAuth consent screen with user type **Internal** (only your Google Workspace organization can sign in), and an OAuth client of type *Web application* with the redirect URI `https://<domain>/auth/google/callback` (plus `https://<dev-domain>/auth/google/callback` for each dev VM that should allow sign-in). If the Workspace restricts third-party app access (API controls), a Workspace admin must allow the client first; see [auth-google-oauth-customer-setup.md](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/auth-google-oauth-customer-setup.md).
3. Store the client in Secret Manager and let the VM read it:

```bash
gcloud secrets create google-oauth-client-id --replication-policy=automatic --project=<YOUR_GCP_PROJECT_ID>
gcloud secrets create google-oauth-client-secret --replication-policy=automatic --project=<YOUR_GCP_PROJECT_ID>
# pipe each value from your secret store so it never shows in the terminal or shell history, e.g. with 1Password;
# the subshell stops at the first failed read or upload; rerun it until it prints "both added"
(
  set -euo pipefail
  op read "op://<vault>/<item>/client_id" | gcloud secrets versions add google-oauth-client-id --data-file=- --project=<YOUR_GCP_PROJECT_ID>
  op read "op://<vault>/<item>/client_secret" | gcloud secrets versions add google-oauth-client-secret --data-file=- --project=<YOUR_GCP_PROJECT_ID>
  echo "both added"
)
```

```hcl
runtime_secrets = ["keboola-storage-token", "google-oauth-client-id", "google-oauth-client-secret"]  # drop the token when data_source != "keboola"
```

## Step 3 — Configure this repo

```bash
gh secret set GCP_SA_KEY < path/to/agnes-deploy-<project>-key.json
rm path/to/agnes-deploy-<project>-key.json   # ⚠ NEVER COMMIT; local runs use your own gcloud login (Step 5)
```

Edit `terraform/main.tf`:
- `backend.bucket` = `agnes-<your-project>-tfstate`
- `backend.prefix` = `<your-customer-name>`

Fill in the remaining values in `terraform/terraform.tfvars` (created in Step 2).

`prod_instance` and each `dev_instances` entry are passed to the module unchanged (except that a prod `tls_mode` left out or null becomes `"none"`, `domain` and `domain_alias` are trimmed on every VM, and a domain requires `tls_mode = "caddy"`), so every field of the module's `prod_instance` / `dev_instances` object is available (sizing, `deletion_protection`, `capacity_reservation` (set it when the VM is first created; turning it on or off on a running VM replaces the VM, so follow the capacity-guard procedure in [DEPLOYMENT.md](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/DEPLOYMENT.md) and run that apply locally, since the Actions apply-dev job forwards only `*agnes-dev*` replace targets), `data_apps_enabled`, `chat_provider`, `llm_vertex`, branding, ...). The module types and validates them; see `variables.tf` of the module at the ref pinned in `terraform/main.tf` (for `infra-v1.53.0`: [`variables.tf`](https://github.com/keboola/agnes-the-ai-analyst/blob/infra-v1.53.0/infra/modules/customer-instance/variables.tf)). A field the pinned module does not know is dropped without an error, so check the spelling. `dispatcher_enabled` and `otel_collector_enabled` also need module-wide inputs (`dispatcher_*`, `otel_collector`) added to the module call in `terraform/main.tf`. All VMs share one service account, so a secret granted for one VM is readable from every VM of the deployment.

## Step 4 — Configure GitHub environments

Go to: Settings → Environments → New environment.

**Create `dev`:** no protection rules.

**Create `prod`:**
- Required reviewers: add yourself or your ops team
- Wait timer: 5 minutes
- Deployment branches: `Selected branches and tags → main`

## Step 5 — First apply

```bash
cd terraform
gcloud auth application-default login
terraform init
terraform plan
terraform apply
```

Run applies locally. The Actions workflows have no `terraform.tfvars` (it is gitignored) and no `TF_VAR_*` inputs, so they can only apply once your deployment repo gives them one; their smoke test also needs the DNS A-record of Step 6.

Output will show `prod_ip` and `prod_url` (`https://<domain>` with `tls_mode = "caddy"`, `http://<prod_ip>:8000` otherwise; a `domain` requires `"caddy"`).

## Step 6 — First admin sign-in

The Internal consent screen admits every user of your Workspace. If only some of its email domains should get access, sign in and set `auth.allowed_domain` (below) right after DNS goes live, before announcing the URL; until then any Workspace user who finds it can sign in.

Point the domain's DNS A-record at `terraform output -raw prod_ip` and wait until `<prod_url>/api/health` answers over HTTPS. Then open `<prod_url>/login` (`terraform output -raw prod_url`) and sign in with Google as `seed_admin_email`. Then, under `/admin/server-config`, set `auth.allowed_domain` to the email domains you own: without it, any Google account the OAuth client accepts can sign in and get an account.

If the login page shows no Google button, either the VM read the OAuth secrets as empty at boot, or the instance's auth provider list leaves Google out (see [auth-google-oauth-customer-setup.md](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/auth-google-oauth-customer-setup.md)). For empty secrets: make sure both secrets are listed in `runtime_secrets` and that apply has run since, and that the newest (`latest`) version of each is enabled and not empty; then reboot the VM cleanly; this needs the IAP API (`gcloud services enable iap.googleapis.com`) and your own IAP tunnel and OS Login sudo access (`gcloud compute ssh <prod_instance.name> --zone=<zone> --project=<project> --tunnel-through-iap --command="sudo systemctl reboot"`) so the startup script reads them again.

Dev VMs have the same passwordless admin and default to plain HTTP, so they cannot use Google sign-in as they are. A dev VM set up for sign-in in Step 2 needs its A-record (`terraform output -json instance_ips`) and `auth.allowed_domain` on that instance too. A VM keeps the startup script it was created with, so an existing plain-HTTP dev VM switched to Caddy must be replaced before its HTTPS callback works. If it has `deletion_protection = true`, first apply only `deletion_protection = false` (keep its current `tls_mode` and `domain`, so it stays reachable). Then set `domain` and `tls_mode = "caddy"` and replace it with the capacity-guard procedure in [DEPLOYMENT.md](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/DEPLOYMENT.md) (replace address `module.agnes.google_compute_instance.vm["<dev-name>"]`), and finally apply `deletion_protection = true` again.

## Finding your instance URLs and IPs

Terraform is the source of truth. Do **not** hardcode IPs anywhere — they persist across VM replacement (static addresses), but documenting them manually goes stale when anyone recreates the infra.

```bash
cd terraform
gcloud auth application-default login

# Single prod IP
terraform output -raw prod_ip
# 34.77.102.61

# Map of all instances (prod + every dev_instances entry)
terraform output -json instance_ips | jq
# {
#   "agnes-prod": "34.77.102.61",
#   "agnes-dev":  "34.77.94.14"
# }

# JWT secret reference (for app restarts after rotation)
terraform output -raw jwt_secret_name

# Daily backup policy (for 'gcloud compute snapshots list' filtering)
terraform output -raw backup_policy_id
```

Alternative (without Terraform, direct from GCP):

```bash
gcloud compute addresses list \
    --project=<YOUR_GCP_PROJECT_ID> \
    --filter="name~agnes-" \
    --format="table(name, address, status, users)"
```

Or via GCP Console: https://console.cloud.google.com/networking/addresses/list?project=&lt;YOUR_GCP_PROJECT_ID&gt;

**When a VM is recreated** (e.g. `terraform apply -replace=module.agnes.google_compute_instance.vm["agnes-prod"]`), the static IP is preserved — the same address is reattached to the new VM. URLs do not change.

If you have a custom domain, point a DNS A-record at the static IP once; all future VM replacements keep the same address.

## Upgrade flows

### App image (code changes in upstream Agnes)

Automatic via cron (every 5 minutes) if `upgrade_mode = "auto"` in tfvars. Otherwise, manual:

```bash
gcloud compute ssh agnes-prod --zone=... --project=... --command="sudo /usr/local/bin/agnes-auto-upgrade.sh"
```

### Infra module (changes in `keboola/agnes-the-ai-analyst//infra/modules/customer-instance`)

Update the module ref in `terraform/main.tf`:

```hcl
source = "github.com/keboola/agnes-the-ai-analyst//infra/modules/customer-instance?ref=infra-v1.X.Y"
```

Open a PR → `terraform plan` runs → review → merge → `terraform apply` runs (dev auto, prod gated).

### Scaling dev VMs (add a branch-pinned dev env)

Edit `terraform.tfvars`:

```hcl
dev_instances = [
  { name = "agnes-dev",           image_tag = "dev" },
  { name = "agnes-alice-feature", image_tag = "dev-feature-alice-xyz" },
]
```

PR → plan → merge → new dev VM spawned. No GitHub env / SA changes needed.

## Content directories

In addition to Terraform-managed infrastructure, this template ships **content** that an Agnes server pulls from your fork: the initial analyst workspace, your curated marketplace, and the install-prompt template. Each lives in its own sub-tree and is registered with the Agnes server via a different admin endpoint. The three contracts are independent — the workspace parser only reads `workspace/`, the marketplace parser only reads `.claude-plugin/` + `plugins/`, and the install-prompt loader only reads `install-prompt/`.

| Path it owns | Registered in Agnes via | OSS contract |
|---|---|---|
| `workspace/` | `/admin/server-config` → Initial Workspace Template, URL = this repo | [`docs/initial-workspace-override.md`](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/initial-workspace-override.md) |
| `.claude-plugin/marketplace.json` + `plugins/*` | `/admin/marketplaces`, URL = this repo | [`docs/marketplace.md`](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/marketplace.md) |
| `install-prompt/template.md.tmpl` | `/admin/server-config` → Install-prompt template, URL = this repo | [`docs/seed-repo-contract.md`](https://github.com/keboola/agnes-the-ai-analyst/blob/main/docs/seed-repo-contract.md) |

### `workspace/` — Initial Workspace Template

Shipped to analyst laptops on `agnes init`. The template ships a **vendor-agnostic baseline** — copy this fork into your own private infra repo and customize the placeholder content (CLAUDE.md rules, AGNES_WORKSPACE.md commands) to match your deployment.

| File | Purpose | Customize? |
|---|---|---|
| `workspace/CLAUDE.md` | Project instructions Claude Code loads at session start | Yes — replace the placeholder section with your team's metrics workflow, query patterns, on-call playbooks |
| `workspace/AGNES_WORKSPACE.md` | Human-readable doc — what `agnes init` installed | Optional — the default text is generic |
| `workspace/.claude/settings.json` | Hooks (`agnes pull`/`agnes push`/`agnes self-upgrade`), permissions, `statusLine`, model | Optional — defaults work for most deployments |
| `workspace/.claude/commands/` | `/agnes-private` + `/update-agnes-plugins` slash commands | No — these are baseline Agnes commands |
| `workspace/.claude/CLAUDE.local.md` | Stub for analyst personal notes (preserved across `agnes init --force`) | No — analysts edit this themselves |
| `workspace/.claude/skills/connector-*/SKILL.md` | Connector-specific skills (Asana, Atlassian, Google Workspace) loaded by Claude when the analyst grants matching credentials | Add new connectors as you wire them up |

Sync workflow: after editing under `workspace/`, an admin clicks **Sync now** at `/admin/server-config` on Agnes. Analysts pick up new content on their next `agnes init --force`.

### `.claude-plugin/` + `plugins/` — Curated Marketplace

| File | Purpose |
|---|---|
| `.claude-plugin/marketplace.json` | Manifest — list your curated plugins here (skeleton ships empty) |
| `plugins/<slug>/` | The actual plugins, each with its own `plugin.json` per the Claude Code plugin format |

Sync workflow: Agnes scheduler clones nightly at 03:00 UTC. Manual re-sync via **Sync now** at `/admin/marketplaces`.

### `install-prompt/` — Install-prompt Template

The Mustache-style template Agnes renders into the one-page **install prompt** an analyst sees after admin onboarding. Variables (`{{ instance.name }}`, `{{ server.url }}`, `{{ server.hostname }}`, `{{ user.* }}`, `{{ today }}`) come from Agnes's Jinja render context and are filled in server-side per tenant; see `docs/seed-repo-contract.md` in the Agnes repo for the full list. Customize the wording to match your onboarding tone; the template references the connector skills directly so the analyst's first Claude Code session knows which connectors to enable.

## Directory structure

```
.
├── terraform/                   # Infra-as-code
│   ├── main.tf                  #   Module reference; don't customize (PR upstream module changes instead)
│   ├── variables.tf             #   Input schema
│   ├── terraform.tfvars.example #   Copy to terraform.tfvars (gitignored)
│   └── .gitignore
├── .github/workflows/
│   ├── plan.yml                 # PR trigger: terraform plan, comment on PR
│   └── apply.yml                # main push: apply-dev → apply-prod (gated)
├── workspace/                   # Initial Workspace Template — shipped on `agnes init`
│   ├── CLAUDE.md                #   Project rules (customize for your team)
│   ├── AGNES_WORKSPACE.md       #   Human-readable workspace docs
│   └── .claude/
│       ├── settings.json        #   Hooks + permissions + statusLine
│       ├── CLAUDE.local.md      #   Stub for analyst personal notes
│       ├── commands/            #   /agnes-private + /update-agnes-plugins
│       └── skills/              #   Connector skills (asana, atlassian, gws)
├── .claude-plugin/
│   └── marketplace.json         # Curated marketplace manifest (skeleton ships empty)
├── plugins/                     # Curated Claude Code plugins (skeleton ships empty)
├── install-prompt/
│   └── template.md.tmpl         # Install-prompt template rendered per tenant
├── config/                      # Customer-specific overrides (instance.yaml, branding)
└── README.md
```

## Secrets checklist

- `GCP_SA_KEY` (GitHub secret) — SA JSON key with Terraform-scoped roles
- `keboola-storage-token` (GCP Secret Manager, manual create) — only if `data_source = keboola`
- `google-oauth-client-id`, `google-oauth-client-secret` (GCP Secret Manager, manual create, listed in `runtime_secrets`) — Google sign-in, needed for the first admin
- `agnes-<customer>-jwt-secret`, `agnes-<customer>-session-secret`, `agnes-<customer>-postgres-password` (GCP Secret Manager, TF-managed) — auto-generated, read at every boot; granted by the module, so do not list them in `runtime_secrets`

## Security notes

- JWT secret rotates on `terraform apply -replace=module.agnes.google_secret_manager_secret_version.jwt` (invalidates all sessions).
- Keboola token rotation: `gcloud secrets versions add keboola-storage-token` + `sudo docker compose restart` on each VM.
- SA key rotation: generate new key, update `GCP_SA_KEY` secret, delete old key in GCP IAM.

## Support

File issues in [keboola/agnes-the-ai-analyst](https://github.com/keboola/agnes-the-ai-analyst/issues).
