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
  description = "Email of the first admin user. The VM creates this admin at startup, without a password; it signs in with Google (see README Step 6)."
  type        = string
  validation {
    condition     = length(trimspace(var.seed_admin_email)) <= 254 && can(regex("^[A-Za-z0-9_%+-]+(\\.[A-Za-z0-9_%+-]+)*@", trimspace(var.seed_admin_email))) && length(split("@", trimspace(var.seed_admin_email))[0]) <= 64 && can(regex("@([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,63}$", trimspace(var.seed_admin_email))) && length(split("@", trimspace(var.seed_admin_email))) == 2
    error_message = "seed_admin_email must be a plain email address such as admin@example.com: without a seeded admin the unauthenticated bootstrap endpoint stays open."
  }
  validation {
    condition     = lower(trimspace(var.seed_admin_email)) != "scheduler@system.local"
    error_message = "seed_admin_email must be a human admin, not the reserved scheduler@system.local service identity."
  }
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

variable "image_repo" {
  description = "Agnes image repository the VMs pull, in Google Artifact Registry (<region>-docker.pkg.dev/<project>/<repo>/agnes). The published ghcr.io image is private, so a VM cannot pull it anonymously. Grant the vm_service_account output roles/artifactregistry.reader on that repository before the VMs boot."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]+(-[a-z0-9]+)*-docker\\.pkg\\.dev(/[a-z0-9]([a-z0-9._-]*[a-z0-9])?){3,}$", var.image_repo))
    error_message = "image_repo must be an Artifact Registry path such as europe-west1-docker.pkg.dev/<project>/<repo>/agnes (the VM authenticates only to *-docker.pkg.dev)."
  }
}

variable "runtime_secrets" {
  description = "Secret Manager secret names the VM may read. Null (default) = [\"keboola-storage-token\"] when data_source = \"keboola\", otherwise []. A set list replaces the default entirely, so a keboola deployment must keep keboola-storage-token in it (and so must a deployment moving away from keboola until every VM booted with the keboola startup script is replaced). Every listed secret must exist before apply."
  type        = list(string)
  default     = null
}

variable "prod_instance" {
  description = "Prod VM configuration, passed to the module unchanged except that a missing tls_mode becomes \"none\" (the module's own default is \"caddy\", which needs a domain) and surrounding spaces are trimmed from domain and domain_alias. Every field of the module's prod_instance object is accepted and typed by the module (see infra/modules/customer-instance/variables.tf at the pinned ref); fields left out take the module's defaults."
  type        = any
  default = {
    name      = "agnes-prod"
    image_tag = "stable"
  }
  validation {
    condition     = try(var.prod_instance.tls_mode, null) == null ? true : contains(["none", "caddy"], var.prod_instance.tls_mode)
    error_message = "prod_instance.tls_mode must be \"none\" or \"caddy\"."
  }
  validation {
    condition = alltrue([
      for field in ["domain", "domain_alias"] :
      try(trimspace(var.prod_instance[field]), "") == "" ? true : length(trimspace(var.prod_instance[field])) <= 253 && can(regex("^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,63}$", trimspace(var.prod_instance[field])))
    ])
    error_message = "prod_instance.domain and domain_alias must each be one hostname such as agnes.example.com."
  }
  validation {
    condition     = try(trimspace(var.prod_instance.domain_alias), "") == "" || (try(trimspace(var.prod_instance.domain), "") != "" && lower(try(trimspace(var.prod_instance.domain_alias), "")) != lower(try(trimspace(var.prod_instance.domain), "")))
    error_message = "prod_instance.domain_alias needs a prod_instance.domain and must differ from it (case-insensitively)."
  }
  validation {
    condition     = alltrue([for env_name in values(try(var.prod_instance.runtime_secret_env, null) == null ? {} : var.prod_instance.runtime_secret_env) : !startswith(upper(env_name), "SEED_ADMIN_")])
    error_message = "prod_instance.runtime_secret_env must not set SEED_ADMIN_* variables: they would override the validated seed_admin_email."
  }
  validation {
    condition     = try(var.prod_instance.tls_mode, null) != "caddy" || try(trimspace(var.prod_instance.domain), "") != ""
    error_message = "prod_instance.tls_mode = \"caddy\" needs a non-empty prod_instance.domain."
  }
  validation {
    condition     = try(trimspace(var.prod_instance.domain), "") == "" || try(var.prod_instance.tls_mode, null) == "caddy"
    error_message = "prod_instance.domain needs tls_mode = \"caddy\" in this template (tls_mode = \"none\" with a domain needs corporate certificates on the VM, which this root does not set up)."
  }
}

variable "dev_instances" {
  description = "List of dev VMs, passed to the module unchanged except that surrounding spaces are trimmed from domain and domain_alias. Empty list = no dev VMs. Each entry accepts every field of the module's dev_instances object; fields left out take the module's defaults."
  type        = any
  default     = []
  validation {
    condition     = can(concat([], var.dev_instances))
    error_message = "dev_instances must be a list of objects, e.g. [] or [{ name = \"agnes-dev\" }]."
  }
  validation {
    condition = alltrue([
      for inst in var.dev_instances :
      try(inst.tls_mode, null) == null ? true : contains(["none", "caddy"], inst.tls_mode)
    ])
    error_message = "Each dev_instances entry's tls_mode must be \"none\" or \"caddy\"."
  }
  validation {
    condition = alltrue(flatten([
      for inst in var.dev_instances : [
        for field in ["domain", "domain_alias"] :
        try(trimspace(inst[field]), "") == "" ? true : length(trimspace(inst[field])) <= 253 && can(regex("^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,63}$", trimspace(inst[field])))
      ]
    ]))
    error_message = "Each dev_instances entry's domain and domain_alias must each be one hostname such as dev.example.com."
  }
  validation {
    condition = alltrue([
      for inst in var.dev_instances :
      try(trimspace(inst.domain_alias), "") == "" || (try(trimspace(inst.domain), "") != "" && lower(try(trimspace(inst.domain_alias), "")) != lower(try(trimspace(inst.domain), "")))
    ])
    error_message = "A dev_instances entry's domain_alias needs a domain and must differ from it (case-insensitively)."
  }
  validation {
    condition = alltrue(flatten([
      for inst in var.dev_instances : [
        for env_name in values(try(inst.runtime_secret_env, null) == null ? {} : inst.runtime_secret_env) : !startswith(upper(env_name), "SEED_ADMIN_")
      ]
    ]))
    error_message = "A dev_instances entry's runtime_secret_env must not set SEED_ADMIN_* variables: they would override the validated seed_admin_email."
  }
  validation {
    condition = alltrue([
      for inst in var.dev_instances :
      try(inst.tls_mode, null) != "caddy" || try(trimspace(inst.domain), "") != ""
    ])
    error_message = "A dev_instances entry with tls_mode = \"caddy\" needs a non-empty domain."
  }
  validation {
    condition = alltrue([
      for inst in var.dev_instances :
      try(trimspace(inst.domain), "") == "" || try(inst.tls_mode, null) == "caddy"
    ])
    error_message = "A dev_instances entry with a domain needs tls_mode = \"caddy\" in this template (tls_mode = \"none\" with a domain needs corporate certificates on the VM, which this root does not set up)."
  }
}

variable "alert_webhook_url" {
  description = "Webhook for the host-side watchdog + DB-backup-verify alerts (Slack / Google Chat compatible {\"text\": ...} POST). Empty (default) = log-only on the VM. Requires module >= infra-v1.14.0. Keep the URL out of the repo — supply via terraform.tfvars or a CI secret."
  type        = string
  default     = ""
  sensitive   = true
}
