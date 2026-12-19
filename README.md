# Observability Stack on GCP (Always Free Tier)

[![Validate Configs](https://github.com/maryfranks/otel-collector/actions/workflows/validate-configs.yaml/badge.svg)](https://github.com/maryfranks/otel-collector/actions/workflows/validate-configs.yaml)

A self-bootstrapping, low-cost observability pipeline deployed on a Google Cloud Platform (GCP) `e2-micro` VM running Debian 12. Infrastructure is provisioned with **OpenTofu**, host configuration is managed with **Ansible**, runtime secrets are fetched from **Google Secret Manager**, and all services run via **Docker Compose** behind an outbound **Cloudflare Tunnel**.

## Production Usage & Live Dashboard

This repository is a sanitized public mirror of the shared telemetry backbone powering my web games (**[The Library](https://thelibrary.littlefuzzydinos.com)** and **Clocktower** (WIP)). Browser and client applications emit OTLP/HTTP metrics over CORS (`:4318`), and workloads are separated in VictoriaMetrics and Grafana using the `service.name` resource attribute.

* **Live Public Dashboard (`thelibrary` Death Toll):** [stats.littlefuzzydinos.com/d/thelibrary/death-toll](https://stats.littlefuzzydinos.com/d/thelibrary/death-toll)

![thelibrary Death Toll Grafana Dashboard](docs/death-toll-dashboard.png)

> [!NOTE]
> **Why use a sanitized public mirror?** The live production configuration for this stack is kept in a private repository for operational security. I don't want to publicly expose real GCP project IDs, Tailscale hostnames, Secret Manager secret IDs, CORS `allowed_origins`, etc. Everything here is the exact same architecture with `.example` placeholders.

## Architecture & Design Overview

The architecture separates **public ingress**, **secret hydration**, and **administrative access** into distinct boundaries while staying strictly within GCP's Always-Free compute (`e2-micro`, 1 GB RAM) and storage (`30 GB pd-standard` total) limits.

```mermaid
flowchart TB
    subgraph Public["Public Internet & Edge"]
        Apps["Client Applications<br/>(OTLP HTTP :4318 / gRPC :4317)"]
        Users["Dashboard Viewers<br/>(HTTPS)"]
        CF["Cloudflare Edge & Tunnel<br/>(Zero Public Inbound Ports)"]
    end

    subgraph Ops["Deployment & Access Control Plane"]
        GHA["GitHub Actions<br/>(deploy-telemetry.yaml)"]
        TS["Tailscale Mesh VPN<br/>(Tailscale SSH)"]
        IAP["GCP Identity-Aware Proxy<br/>(35.235.240.0/20 → :22 Bootstrap)"]
        GSM["GCP Secret Manager<br/>(Tunnel Token & Grafana Password)"]
    end

    subgraph GCP["GCP Always-Free Compute (e2-micro · Debian 12)"]
        BootDisk[("Boot Disk · 10 GB pd-standard<br/>(Ephemeral OS & Container Runtime)")]
        Systemd["systemd (telemetry-stack.service)<br/>+ start-stack.sh Secret Hydration"]

        subgraph Compose["Docker Compose Bridge Network (/opt/telemetry)"]
            CFD["cloudflared<br/>(Outbound Tunnel)"]
            OTel["OTel Collector Contrib<br/>(memory_limiter → batch)"]
            VM["VictoriaMetrics<br/>(:8428 · 12-mo retention)"]
            GF["Grafana OSS<br/>(:3000 · Anonymous Viewer)"]
        end

        DataDisk[("Persistent Data Disk · 20 GB pd-standard<br/>/mnt/disks/data (Decoupled Lifecycle)")]
    end

    %% Ingress Flow
    Apps -->|"OTLP/HTTP & gRPC"| CF
    Users -->|"HTTPS"| CF
    CF <-->|"Encrypted Outbound Tunnel"| CFD
    CFD -->|"HTTP :4318 / gRPC :4317"| OTel
    CFD -->|"HTTP :3000"| GF

    %% Internal Telemetry Flow
    OTel -->|"Prometheus Remote Write<br/>:8428/api/v1/write"| VM
    GF <-->|"PromQL Data Source<br/>:8428"| VM

    %% Storage & Host Binding
    BootDisk --- Systemd
    VM -.->|"/storage"| DataDisk
    GF -.->|"/var/lib/grafana"| DataDisk

    %% Secrets & Deployment Flow
    GSM -.->|"Fetched at Boot / Restart"| Systemd
    Systemd -->|"Launches & Supervises"| Compose
    GHA -->|"Tailscale SSH"| TS
    TS -.->|"Ansible Playbook (site.yaml)"| GCP
    IAP -.->|"Initial Tailscale Bootstrap"| GCP
```

### Key Architectural Decisions

* **Zero-Cost Always-Free Footprint:** Sized to fit inside GCP's perpetual free tier (`e2-micro` with 1 GB RAM and a 10 GB boot / 20 GB data `pd-standard` disk split) without triggering billing charges.
* **VictoriaMetrics over Prometheus:** Uses single-node VictoriaMetrics (`~35–60 MB` idle footprint) instead of standard Prometheus (`~150–300 MB+`) to preserve headroom under the 1 GB host ceiling while keeping full PromQL compatibility.
* **Zero-Trust Outbound Ingress (`cloudflared`):** Routes public OTLP (`:4317` gRPC / `:4318` HTTP) and Grafana (`:3000`) traffic through an encrypted outbound Cloudflare Tunnel, eliminating public firewall openings.
* **Decoupled Persistent Storage:** Separates stateless compute (10 GB boot disk) from time-series blocks and dashboard state (20 GB disk mounted at `/mnt/disks/data`), allowing full VM rebuilds without data loss.
* **Runtime Secret Hydration:** Fetches the Cloudflare Tunnel token and Grafana admin password from Google Secret Manager via `start-stack.sh` at `systemd` startup—no secrets are committed to Git or baked into disk images.

*For full component breakdowns, memory budgets, and technology comparisons, see [`docs/architecture.md`](docs/architecture.md).*

### Stack Layers

* **OpenTofu (`terraform/`)**: Provisions the `e2-micro` GCE instance, decoupled 20 GB `pd-standard` persistent disk, dedicated runtime service account, Google Secret Manager secret resources and IAM bindings, a GCS state bucket, an IAP-only SSH firewall rule, and Cloud Monitoring alert policies.
* **Ansible (`ansible/`)**: Formats and mounts `/mnt/disks/data`, installs Tailscale (with Tailscale SSH) and Docker CE, deploys the telemetry configuration files, and configures `telemetry-stack.service`.
* **Telemetry Stack (`otel-collector/`)**: Runs `cloudflared`, `otel-collector-contrib` (`memory_limiter` + `batch` processors), `victoria-metrics` (`:8428`), and `grafana` (`:3000`) with strict container memory limits.

---

## Required Google Secret Manager Secrets

OpenTofu creates the secret containers in Google Secret Manager and grants `roles/secretmanager.secretAccessor` to the VM's service account (`otel-collector-sa`). Before starting the stack, you must add a secret version to each secret:

| Secret Variable / Placeholder | Description | Expected Payload Format |
| :--- | :--- | :--- |
| `CLOUDFLARE_TUNNEL_SECRET_ID` (e.g., `cloudflare-tunnel-token`) | Token for `cloudflared` from the Cloudflare Zero Trust Dashboard | Raw plain-text tunnel token string (no trailing newline) |
| `GRAFANA_ADMIN_PASSWORD_SECRET_ID` (e.g., `grafana-admin-password`) | Password for the Grafana `admin` user | Raw plain-text password string (no trailing newline) |

Example commands to populate secret versions:

```bash
printf '%s' 'CLOUDFLARE_TUNNEL_TOKEN' | gcloud secrets versions add CLOUDFLARE_TUNNEL_SECRET_ID --data-file=-
printf '%s' 'GRAFANA_ADMIN_PASSWORD' | gcloud secrets versions add GRAFANA_ADMIN_PASSWORD_SECRET_ID --data-file=-
```

At runtime, `/opt/telemetry/start-stack.sh` (rendered from `ansible/roles/telemetry_stack/templates/start-stack.sh.j2`) retrieves an OAuth token from the GCE instance metadata server and fetches the latest version of each secret directly from the Secret Manager REST API.

---

## Configuration & `.example` Files

Before deploying, copy and customize the provided `.example` templates and replace all placeholders:

1. **OpenTofu Backend (`terraform/main.tf`)**:
   - Replace `TF_STATE_BUCKET` with your globally-unique GCS bucket name (or pass `-backend-config="bucket=..."` during `tofu init`).
2. **OpenTofu Variables (`terraform/terraform.tfvars.example` -> `terraform/terraform.tfvars`)**:
   - Copy `terraform/terraform.tfvars.example` to `terraform/terraform.tfvars` and set `project_id`, `region`, `zone`, `tf_state_bucket_name`, `tunnel_secret_id`, and `grafana_secret_id`.
   - Set `notification_channel_ids` to a list of existing Cloud Monitoring notification channel IDs (e.g., `projects/<project>/notificationChannels/<id>`), or leave it empty (`[]`) to deploy alert policies without notifications.
3. **Ansible Inventory (`ansible/hosts.yaml.example` -> `ansible/hosts.yaml`)**:
   - Copy `ansible/hosts.yaml.example` to `ansible/hosts.yaml` and set `ansible_host` and `ansible_user`.
4. **Ansible Group Vars (`ansible/group_vars/telemetry.yaml`)**:
   - Update `telemetry_stack_gcp_project_id`, `telemetry_stack_tunnel_secret_id`, and `telemetry_stack_grafana_secret_id` to match the target GCP project and Secret Manager secret IDs.
5. **Domains & CORS (`otel-collector/`)**:
   - In `otel-collector/docker-compose.yml`, update `GF_SERVER_ROOT_URL` to your Grafana public URL (e.g., `https://grafana.example.com`).
   - In `otel-collector/otel-collector-config.yaml`, update `receivers.otlp.protocols.http.cors.allowed_origins` with your allowed client origins.
6. **Optional `.env` Reference (`.env.example`)**:
   - Provided for local testing with `docker compose` if not running via `start-stack.sh`.
7. **GitHub Actions Workflow (`.github/workflows/deploy-telemetry.yaml.example` -> `.github/workflows/deploy-telemetry.yaml`)**:
   - Copy `.github/workflows/deploy-telemetry.yaml.example` to `.github/workflows/deploy-telemetry.yaml` to enable automated deployments.
   - Configure repository secrets `TS_OAUTH_CLIENT_ID` and `TS_OAUTH_SECRET`, and repository variables `VM_TAILSCALE_HOST` and `VM_SSH_USER` (used to generate `ansible/hosts.yaml` at runtime).

---

## Deployment Quickstart

1. **Provision Infrastructure with OpenTofu**:
   > [!NOTE]
   > **GCS State Bucket Bootstrap:** `terraform/main.tf` configures `backend "gcs"` for a bucket that `terraform/storage.tf` also creates. On a brand-new environment, `tofu init` will fail if that bucket doesn't exist yet. Use either two-step approach:
   > - **Option A (Migrate from local state):** Temporarily comment out the `backend "gcs"` block in `terraform/main.tf`, run `tofu init && tofu apply -target=google_storage_bucket.tf_state`, uncomment `backend "gcs"`, and run `tofu init -migrate-state && tofu apply`.
   > - **Option B (Pre-create & import):** Create the bucket first (`gcloud storage buckets create gs://TF_STATE_BUCKET --location=GCP_REGION --uniform-bucket-level-access`), then run `tofu init`, `tofu import google_storage_bucket.tf_state TF_STATE_BUCKET`, and `tofu apply`.

   ```bash
   cd terraform
   tofu init
   tofu apply
   ```
2. **Populate Secret Manager Versions** (see commands above).
3. **Bootstrap Tailscale on the New VM** (once per VM via IAP SSH):
   ```bash
   gcloud compute ssh otel-collector-vm --zone=GCP_ZONE --tunnel-through-iap
   curl -fsSL https://tailscale.com/install.sh | sh && sudo tailscale up --ssh
   ```
4. **Configure & Start the Stack with Ansible**:
   ```bash
   cd ansible
   ansible-galaxy collection install -r requirements.yaml
   ansible-playbook site.yaml
   ```
5. **Verify Services**:
   ```bash
   ssh SSH_USER@VM_HOST "docker ps"
   ```

## Pipeline Verification (Smoke Test)

Use `scripts/smoke-test.sh` to verify end-to-end metric ingestion from the OTel Collector (`:4318`) into VictoriaMetrics (`:8428`). The script sends a unique OTLP/HTTP metric payload and polls VictoriaMetrics until the batched data point appears in storage.

1. **Make the script executable** (first time only):
   ```bash
   chmod +x scripts/smoke-test.sh
   ```

2. **Run over Tailscale SSH against the deployed VM**:
   ```bash
   ssh SSH_USER@VM_HOST 'bash -s' < scripts/smoke-test.sh
   ```

3. **Test public Cloudflare Tunnel ingress** (optional, run locally while forwarding `:8428` or directly on the VM):
   ```bash
   OTEL_ENDPOINT=https://otel.example.com ./scripts/smoke-test.sh
   ```


## Note on AI Usage in This Project
I built the original OTel Collector pipeline in my private repo myself. When I decided to showcase the stack, I had an agent work in that repo to sanitize all of the config into an `export` directory. I moved that directory out of the repo and turned it into a new repository. I had the agent generate most of the docs in this repo from a loose assortment of architecture documents and a description I provided about keeping the running costs for the stack at $0.

After testing and asking a fresh agent to review for completeness, I ended up with a list of things that needed to be fixed in the actual, running infra as well. I fixed those items there myself and then wrote up summaries that I fed to an agent to create tickets in the repo backlog. I had my agents iterate over those tickets using a `gh-issue-pipeline` skill to mirror those changes to this repo. To see my agent configs, see my public [agents repo](https://github.com/maryfranks/agents).
