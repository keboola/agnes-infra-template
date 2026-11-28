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
  prod_instance = merge(var.prod_instance, {
    tls_mode = coalesce(try(var.prod_instance.tls_mode, null), "none")
  })
  prod_domain = try(trimspace(local.prod_instance.domain), "")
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
  seed_admin_email  = var.seed_admin_email
  data_source       = var.data_source
  keboola_stack_url = var.keboola_stack_url
  prod_instance     = local.prod_instance
  dev_instances     = var.dev_instances
  runtime_secrets   = local.runtime_secrets

  enable_seed_password = var.enable_seed_password
  seed_admin_password  = var.seed_admin_password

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
  description = "Base URL of the prod instance: https://<domain> with Caddy, http://<prod_ip>:8000 otherwise"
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

output "jwt_secret_name" {
  description = "Full resource name of the JWT secret in Secret Manager"
  value       = module.agnes.jwt_secret_name
}
