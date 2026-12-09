# Variables aws specific
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.25.0.0/16"
  validation {
    condition     = can(cidrhost(var.cidr, 0))
    error_message = "cidr must be a valid IPv4 CIDR block (e.g., 10.25.0.0/16)."
  }
}

# Variables specific to self hosted match environments
variable "env_id" {
  description = "The name of the environment, used to name terraformed resources"
  type        = string
  validation {
    condition     = length(var.env_id) >= 3 && length(var.env_id) <= 30 && can(regex("^[a-zA-Z][a-zA-Z0-9-]*$", var.env_id))
    error_message = "env_id must start with a letter and be 3-30 characters long, containing only letters, numbers, and hyphens."
  }
}

variable "env_use" {
  description = "The use case for the environment (e.g., test, staging, prod)"
  type        = string
  validation {
    condition     = length(var.env_use) >= 3 && length(var.env_use) <= 20 && can(regex("^[a-zA-Z][a-zA-Z0-9-]*$", var.env_use))
    error_message = "env_use must start with a letter and be 3-20 characters long, containing only letters, numbers, and hyphens."
  }
}

variable "env_region" {
  description = "The region identifier for the environment (e.g., us1, eu1)"
  type        = string
  validation {
    condition     = length(var.env_region) >= 2 && length(var.env_region) <= 10 && can(regex("^[a-zA-Z][a-zA-Z0-9-]*$", var.env_region))
    error_message = "env_region must start with a letter and be 2-10 characters long, containing only letters, numbers, and hyphens."
  }
}

variable "env_additional_id" {
  description = "An additional identifier for the environment (e.g., sm, db)"
  type        = string
  default     = ""
  validation {
    condition     = length(var.env_additional_id) <= 10 && can(regex("^[a-zA-Z0-9-]*$", var.env_additional_id))
    error_message = "env_additional_id must be up to 10 characters long, containing only letters, numbers, and hyphens."
  }
}

variable "env_class" {
  description = "What this environment is for, emitted as the as-env-class tag: poc (proof of concept or demo), customer or internal."
  type        = string
  default     = "customer"
  validation {
    condition     = contains(["poc", "customer", "internal"], var.env_class)
    error_message = "env_class must be one of 'poc', 'customer', 'internal'."
  }
}

variable "availability_zone_name" {
  description = "For One Zone systems, specify the AWS Availability Zone in which to create the EKS cluster."
  type        = string
}

variable "k8s_namespace" {
  description = "Kubernetes namespace for the application"
  type        = string
  default     = "snicketlabs"
}

variable "external_domain" {
  description = "External domain name for the application"
  type        = string
  default     = "example.sbox.as-priv.net"
  validation {
    condition     = can(regex("^[a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9]$", var.external_domain))
    error_message = "external_domain must be a valid domain name format."
  }
}

variable "certificate_domain" {
  description = "Domain of the ACM certificate the load balancer serves HTTPS with, e.g. \"*.example.com\" or the external_domain itself. It must already exist, be ISSUED, and be in this environment's region: an ALB can only use a certificate from its own region. A certificate issued elsewhere works once imported into ACM. Leave empty only when TLS ends before the load balancer (CloudFront, a CDN or your own proxy): the load balancer then serves HTTP only, and plan warns."
  type        = string
  default     = ""
}

variable "rds_instance_class" {
  description = "RDS instance class for the PostgreSQL database. See docs/deployment-sizing.md for the ladder."
  type        = string
  default     = "db.m5.xlarge"
  validation {
    condition     = can(regex("^db\\.[a-z0-9]+\\.[a-z0-9]+$", var.rds_instance_class))
    error_message = "rds_instance_class must be a valid RDS instance class (e.g., db.t3.small, db.r5.large)."
  }
}

variable "rds_allocated_storage" {
  description = "Initial allocated storage in GB for the RDS PostgreSQL instance"
  type        = number
  default     = 20
}

variable "rds_max_allocated_storage" {
  description = "Maximum storage in GB that RDS autoscaling can grow to"
  type        = number
  default     = 350
}

variable "admin_access_sso_permission_set_names" {
  description = "Names of pre-existing AWS SSO permission sets to grant EKS cluster admin access. These must already exist in your AWS account — this match reference architecture will not create them. Example: [\"infra\", \"developer\"]"
  type        = list(string)
  default     = []
}

variable "admin_access_role_names" {
  description = "Names of pre-existing AWS IAM roles to grant EKS cluster admin access. These must already exist in your AWS account — this match reference architecture will not create them. Example: [\"Infra\", \"DevOps\"]"
  type        = list(string)
  default     = []
}

variable "install_helm_charts" {
  description = "Use helm to install Keda crds instead of kubernetes manifests."
  type        = bool
  default     = true
}

variable "aws_marketplace_product_code" {
  description = "AWS Marketplace product code. Enable this for deployments purchased through AWS Marketplace: resources are tagged aws-apn-id = pc:<code> so AWS attributes your spend to the vendor. Leave empty if this deployment did not come through AWS Marketplace. Use the product code, not the prod-... Product ID."
  type        = string
  default     = ""
  validation {
    condition     = var.aws_marketplace_product_code == "" || can(regex("^[a-z0-9]+$", var.aws_marketplace_product_code))
    error_message = "aws_marketplace_product_code must be the alphanumeric product code, not the prod-... Product ID, or empty to disable."
  }
}

variable "load_balancer_type" {
  description = <<-DESC
    Whether the load balancer Match is published through faces the internet
    ("internet-facing") or only the VPC and whatever you have peered or VPN'd to
    it ("internal").

    Internal removes public access entirely, so load_balancer_ip_ranges then only
    matters for narrowing access further within your own network. Choosing
    internal also means Snicket Labs cannot reach the environment for support —
    agree another route in first.
  DESC
  type        = string
  default     = "internet-facing"
  validation {
    condition     = contains(["internet-facing", "internal"], var.load_balancer_type)
    error_message = "load_balancer_type must be \"internet-facing\" or \"internal\"."
  }
}

variable "load_balancer_ip_ranges" {
  description = <<-DESC
    CIDRs allowed to reach the load balancer, written into the security group the
    EKS Auto Mode controller creates for it.

    The default allows the whole internet. Replace it with your own network
    ranges — office egress, VPN, corporate proxy — if Match should only be
    reachable from them. Everything your users, and any system that calls the
    Match API, come from has to be listed here or it will be refused.
  DESC
  type        = list(string)
  default     = ["0.0.0.0/0"]
  validation {
    condition     = length(var.load_balancer_ip_ranges) > 0
    error_message = "load_balancer_ip_ranges must list at least one CIDR. To take the load balancer off the internet altogether, set load_balancer_type = \"internal\"."
  }
  validation {
    condition     = alltrue([for cidr in var.load_balancer_ip_ranges : can(cidrhost(cidr, 0))])
    error_message = "load_balancer_ip_ranges must all be valid CIDR blocks, e.g. 203.0.113.0/24 or 198.51.100.7/32 for a single address."
  }
}

variable "snicket_labs_remote_lb_access" {
  description = <<-DESC
    Allow Snicket Labs support to reach this environment's load balancer, by
    adding our egress proxy's address to load_balancer_ip_ranges.

    It is a single address and it only takes effect where it would do something:
    the load balancer has to be internet-facing, and there is nothing to add when
    load_balancer_ip_ranges is already open to the internet.

    Set this to false only once you have agreed another support route with us —
    with no way in, we cannot diagnose a failing environment for you.
  DESC
  type        = bool
  default     = true
}


variable "kubernetes_version" {
  description = "EKS control plane version. Set here so the cluster stays on a version you chose rather than moving with the tf-dt-eks module's default. EKS upgrades one minor version at a time."
  type        = string
  default     = "1.36"
}

variable "enabled_log_types" {
  description = "EKS control-plane log types sent to CloudWatch. Audit is most of their volume and ingestion cost; [\"authenticator\"] keeps access debugging for a fraction of it."
  type        = list(string)
  default     = ["api", "audit", "authenticator", "scheduler"]
}

variable "ascp_addon_version" {
  description = "AWS Secrets Store CSI Driver Provider (ASCP) EKS add-on version. Unlike the other add-ons this one does not float to the latest, so it is set explicitly."
  type        = string
  default     = "v3.1.3-eksbuild.1"
}

variable "create_compute_dependent_addons" {
  description = "Create the metrics-server and aws-efs-csi-driver EKS add-ons. Both are Deployments that Terraform waits on until they are healthy, so the stage-1 apply sets this to false and stage 2 creates them. Leave at true otherwise."
  type        = bool
  default     = true
}
