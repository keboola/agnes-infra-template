variable "gcp_project_id" {
  description = "GCP project ID (must have billing enabled)"
  type        = string
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "zone" {
  type    = string
  default = "europe-west1-b"
}

variable "customer_name" {
  description = "Short identifier (e.g. 'acme', 'grpn'). Used as prefix in resource names."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.customer_name))
    error_message = "customer_name must be lowercase, start with a letter, 2-21 chars."
  }
}

variable "seed_admin_email" {
  description = "Email of the first admin user (will be created on first login bootstrap)"
  type        = string
}

variable "data_source" {
  description = "Data source type: keboola | bigquery | csv"
  type        = string
  default     = "keboola"
}

variable "keboola_stack_url" {
  description = "Keboola Stack URL (only if data_source = keboola)"
  type        = string
  default     = ""
}

variable "runtime_secrets" {
  description = "Secret Manager secret names the VM may read. Null (default) = [\"keboola-storage-token\"] when data_source = \"keboola\", otherwise []. Every listed secret must exist before apply."
  type        = list(string)
  default     = null
}

variable "prod_instance" {
  description = "Prod VM configuration, passed to the module unchanged except that a missing tls_mode becomes \"none\" (the module's own default is \"caddy\", which needs a domain). Every field of the module's prod_instance object is accepted and typed by the module (see infra/modules/customer-instance/variables.tf at the pinned ref); fields left out take the module's defaults."
  type        = any
  default = {
    name      = "agnes-prod"
    image_tag = "stable"
  }
}

variable "dev_instances" {
  description = "List of dev VMs, passed to the module unchanged. Empty list = no dev VMs. Each entry accepts every field of the module's dev_instances object; fields left out take the module's defaults."
  type        = any
  default     = []
}

variable "alert_webhook_url" {
  description = "Webhook for the host-side watchdog + DB-backup-verify alerts (Slack / Google Chat compatible {\"text\": ...} POST). Empty (default) = log-only on the VM. Requires module >= infra-v1.14.0. Keep the URL out of the repo — supply via terraform.tfvars or a CI secret."
  type        = string
  default     = ""
  sensitive   = true
}
