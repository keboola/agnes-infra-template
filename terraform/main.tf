terraform {
  required_version = ">= 1.5"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }

  # REPLACE: set bucket and prefix for your customer
  backend "gcs" {
    bucket = "REPLACE-WITH-YOUR-TFSTATE-BUCKET"
    prefix = "REPLACE-WITH-YOUR-CUSTOMER-NAME"
  }
}

locals {
  prod_domain = try(trimspace(var.prod_instance.domain), "")
  prod_instance = merge(var.prod_instance, local.trimmed_hosts[0], {
    tls_mode = try(var.prod_instance.tls_mode, null) == null ? "none" : var.prod_instance.tls_mode
    domain   = try(var.prod_instance.domain, null) == null ? "" : try(trimspace(var.prod_instance.domain), var.prod_instance.domain)
  })
  dev_instances = [
    for i, inst in var.dev_instances : merge(inst, local.trimmed_hosts[i + 1])
  ]
  trimmed_hosts = [
    for inst in concat([var.prod_instance], var.dev_instances) : {
      for field in ["domain", "domain_alias"] :
      field => try(trimspace(inst[field]), inst[field]) if try(inst[field], null) != null
    }
  ]
  prod_url = (
    local.prod_domain != ""
    ? "https://${local.prod_domain}"
    : "http://${module.agnes.prod_ip}:8000"
  )
  runtime_secrets = var.runtime_secrets != null ? var.runtime_secrets : (
    var.data_source == "keboola" ? ["keboola-storage-token"] : []
  )
}

provider "google" {
  project = var.gcp_project_id
  region  = var.region
  zone    = var.zone
}

module "agnes" {
  source = "github.com/keboola/agnes-the-ai-analyst//infra/modules/customer-instance?ref=infra-v1.53.0"

  gcp_project_id    = var.gcp_project_id
  region            = var.region
  zone              = var.zone
  customer_name     = var.customer_name
  seed_admin_email  = trimspace(var.seed_admin_email)
  data_source       = var.data_source
  keboola_stack_url = var.keboola_stack_url
  image_repo        = var.image_repo
  prod_instance     = local.prod_instance
  dev_instances     = local.dev_instances
  runtime_secrets   = local.runtime_secrets

  # Watchdog + DB-backup alerting (module >= infra-v1.14.0). Empty = the
  # watchdog still runs, alerts stay in journald + /var/log/agnes-watchdog.log
  # on the VM. Set to a Slack / Google Chat incoming-webhook URL to get paged.
  alert_webhook_url = var.alert_webhook_url
}

output "prod_ip" {
  description = "External IP of the prod VM; open the UI at prod_url"
  value       = module.agnes.prod_ip
}

output "prod_url" {
  precondition {
    condition     = var.data_source != "keboola" || contains(local.runtime_secrets, "keboola-storage-token")
    error_message = "data_source = \"keboola\" needs keboola-storage-token in runtime_secrets: the VM reads it at every boot."
  }
  precondition {
    condition = length(setintersection(toset(local.runtime_secrets), toset([
      for suffix in ["jwt-secret", "session-secret", "postgres-password"] : "agnes-${var.customer_name}-${suffix}"
    ]))) == 0
    error_message = "runtime_secrets must not list the module-managed agnes-<customer>-jwt-secret, -session-secret or -postgres-password; the module grants them itself."
  }
  description = "Base URL of the prod instance: https://<domain> with tls_mode = \"caddy\", http://<prod_ip>:8000 otherwise"
  value       = local.prod_url
}

output "instance_ips" {
  description = "Map of all instance names to their external IPs"
  value       = module.agnes.instance_ips
}

output "backup_policy_id" {
  description = "Daily snapshot policy attached to the data disks"
  value       = module.agnes.backup_policy_id
}

output "vm_service_account" {
  description = "Service account the VMs run as; grant it roles/artifactregistry.reader on the image_repo repository"
  value       = module.agnes.vm_service_account
}

output "jwt_secret_name" {
  description = "Full resource name of the JWT secret in Secret Manager"
  value       = module.agnes.jwt_secret_name
}
