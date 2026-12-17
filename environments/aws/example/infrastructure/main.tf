locals {
  # Core naming and identification
  cluster_name = module.label.env_name
  app_url      = ["https://${var.external_domain}"]
}

data "aws_caller_identity" "current" {}

## Fetch SSO permission sets based on provided group names and roles
data "aws_iam_roles" "sso_permset" {
  for_each    = toset(var.admin_access_sso_permission_set_names)
  name_regex  = "AWSReservedSSO_${each.key}.*"
  path_prefix = "/aws-reserved/sso.amazonaws.com/"
}

locals {
  infra_admin_roles = {
    for role_name in var.admin_access_role_names : role_name => {
      principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${role_name}"
      policy_associations = {
        admin = {
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
      }
    }
  }

  permission_set_roles = flatten([
    for permsets in data.aws_iam_roles.sso_permset : permsets.arns
  ])

  infra_admin_sso_permission_sets = {
    for permset_role in local.permission_set_roles : element(split("/", permset_role), -1) => {
      principal_arn = permset_role
      policy_associations = {
        admin = {
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
      }
    }
  }
}

module "label" {
  source            = "git::https://github.com/ad-signalio/terraform-utils.git?ref=generic/tf-hosted-modules/tf-dt-naming/v1.0.1"
  env_use           = var.env_use
  env_id            = var.env_id
  env_additional_id = var.env_additional_id
  env_region        = var.env_region
  env_class         = var.env_class
}

locals {
  # Subnets in specific AZ for EKS
  subnets_in_az = [
    for s in module.vpc.private_subnets_detail :
    s.id if s.availability_zone == var.availability_zone_name
  ]
}

module "vpc" {
  source                  = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-vpc/v1.0.1"
  env_name                = module.label.env_name
  tags                    = merge(module.label.tags, local.prm_tags)
  cidr                    = var.cidr
  availability_zone_count = 2
}

module "eks" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-eks/v1.1.1"

  env_name           = module.label.env_name
  tags               = merge(module.label.tags, local.prm_tags)
  kubernetes_version = var.kubernetes_version
  ascp_addon_version = var.ascp_addon_version
  enabled_log_types  = var.enabled_log_types

  # The Secrets Manager entries you create by hand (see README-aws.md). The
  # secret sync's IAM role may read only these, so they must match the names
  # passed to secret_provider_classes below. Only the Honeybadger key: under
  # Distr the agent brings its own registry credentials. For a plain helm
  # install, add "snicketlabs-docker-secret" here too.
  hand_created_secret_names = ["snicketlabs-honeybadger-secret"]

  # These addons are Deployments terraform waits on, so they need compute to
  # become healthy. The built-in node pools provide it in the same apply, so
  # leave this true.
  create_compute_dependent_addons = var.create_compute_dependent_addons
  subnets_in_az                   = tolist(local.subnets_in_az)
  vpc_id                          = module.vpc.vpc
  private_subnet_ids              = module.vpc.private_subnets
  vpc_cidr_block                  = var.cidr

  secret_naming_convention = module.label.env_name
  access_entries           = merge(local.infra_admin_roles, local.infra_admin_sso_permission_sets)

  # The service account secret_provider_classes creates, which reads Secrets
  # Manager through this module's secrets role.
  secret_sync_namespace_service_accounts = ["${var.k8s_namespace}:secret-sync-sa"]

  # EKS Auto Mode's built-in "system" and "general-purpose" node pools, which are
  # this cluster's only compute. The module defaults to false, expecting custom
  # node pools in their place.
  use_builtin_node_pools = true

}

# Monitoring (Prometheus, metrics-server, kube-state-metrics) runs on the
# built-in node pools, which use the cluster primary security group. Nodes from
# a custom NodeClass that selects the node security group (eks_cluster_node_sg)
# only admit the kubelet from the cluster API, so scrapes of their kubelet
# (cAdvisor, `kubectl top`) and node-exporter time out without these rules.
#
# Rules rather than adding the cluster group to such a NodeClass: changing a
# NodeClass drifts every node on it, and Karpenter replaces them.
resource "aws_vpc_security_group_ingress_rule" "node_kubelet_from_cluster" {
  security_group_id            = module.eks.eks_cluster_node_sg
  referenced_security_group_id = module.eks.cluster_primary_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 10250
  to_port                      = 10250
  description                  = "Kubelet from in-cluster monitoring on the built-in pools"
  tags                         = merge(module.label.tags, local.prm_tags)
}

resource "aws_vpc_security_group_ingress_rule" "node_exporter_from_cluster" {
  security_group_id            = module.eks.eks_cluster_node_sg
  referenced_security_group_id = module.eks.cluster_primary_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 9100
  to_port                      = 9100
  description                  = "node-exporter from Prometheus on the built-in pools"
  tags                         = merge(module.label.tags, local.prm_tags)
}

module "ingress_resources" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-ingress-resources/v3.0.0"

  # After the cluster's access entries, or the API refuses the IngressClass.
  # Before v3.0.0 this module could not take a depends_on: environments still on
  # v2.x pass eks_cluster_name instead and need a second apply.
  depends_on = [module.eks]

  # The ingress class and load balancer group are named "snicketlabs-alb".
  # Deployments created before this module's v2.0.0 used "match-alb": keep that
  # name when upgrading, or the load balancer is replaced and its DNS name
  # changes. See "Upgrading from match-alb" in README-aws.md.
  # ingress_class_name = "match-alb"

  # HTTPS. The module looks the certificate up in ACM by domain and puts it on
  # the IngressClassParams; plan fails if no ISSUED certificate matches. Empty
  # means HTTP only -- see the check below.
  certificate_domain = var.certificate_domain

  # Who can reach Match. These default to a public deployment: an
  # internet-facing load balancer open to everyone. See "Load balancer exposure"
  # in README-aws.md before narrowing them.
  scheme                        = var.load_balancer_type
  inbound_cidrs                 = var.load_balancer_ip_ranges
  snicket_labs_remote_lb_access = var.snicket_labs_remote_lb_access
}

# load_balancer_ip_ranges only restricts anything once it stops being 0.0.0.0/0,
# so turning support access off while leaving it open denies us nothing -- the
# load balancer is reachable by everyone, us included. Warn rather than fail:
# the configuration is valid, it just does not mean what it appears to.
check "snicket_labs_remote_lb_access_has_an_effect" {
  assert {
    condition = !(
      var.snicket_labs_remote_lb_access == false
      && var.load_balancer_type == "internet-facing"
      && contains(var.load_balancer_ip_ranges, "0.0.0.0/0")
    )
    error_message = "snicket_labs_remote_lb_access = false denies Snicket Labs nothing while load_balancer_ip_ranges allows 0.0.0.0/0: the load balancer is open to everyone. Narrow load_balancer_ip_ranges to your own networks, or set load_balancer_type = \"internal\"."
  }
}

# Without a certificate the load balancer serves plain HTTP, and nothing fails
# until someone opens the site. That is right when TLS ends before the load
# balancer, so warn rather than fail.
check "load_balancer_has_a_certificate" {
  assert {
    condition     = trimspace(var.certificate_domain) != ""
    error_message = "certificate_domain is empty: the load balancer will serve HTTP only. That is fine if TLS ends before it (CloudFront, a CDN or your own proxy). Otherwise set certificate_domain to an ISSUED ACM certificate in this region, e.g. \"*.example.com\"."
  }
}

# Turns on NetworkPolicy enforcement. EKS Auto Mode accepts NetworkPolicies but
# ignores them until this is applied. Created once the cluster is up, with the
# other Kubernetes resources. Enforcement also applies to any NetworkPolicy already in
# the cluster: see "Network policy enforcement" in README-aws.md before applying
# it to an existing deployment.
module "network_policy" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-eks-network-policy/v1.0.0"

  depends_on = [module.eks]
}

module "auto_mode_storage_class" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-auto-mode-efs-storage-class/v1.0.3"

  depends_on = [module.eks]
}

module "iam_role_for_service_account" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-iam-roles/v1.0.7"

  s3_bucket_name             = "${local.cluster_name}-primary"
  env_name                   = module.label.env_name
  tags                       = merge(module.label.tags, local.prm_tags)
  oidc_provider_arn          = module.eks.eks_cluster.oidc_provider_arn
  oidc_issuer_url            = module.eks.eks_cluster.cluster_oidc_issuer_url
  kubernetes_namespace       = var.k8s_namespace
  kubernetes_service_account = "platform" # the chart's ServiceAccount; fixed by its fullnameOverride, not the release name
  domain_name                = var.external_domain
  adsignal_org               = "autoingest"
}

module "rds-postgres" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-rds-pg/v1.0.7"

  env_name               = module.label.env_name
  tags                   = merge(module.label.tags, local.prm_tags)
  subnet_ids             = tolist(module.vpc.private_subnets)
  instance_class         = var.rds_instance_class
  allocated_storage      = var.rds_allocated_storage
  max_allocated_storage  = var.rds_max_allocated_storage
  vpc_security_group_ids = [module.eks.eks_cluster_node_sg, module.eks.cluster_primary_security_group_id, module.eks.cluster_security_group_id]
  ## if you don't wish to allow access to AWS Secret Manager,
  ## set create_aws_secret to false
  ## create_aws_secret = false
  ## and remove secret_naming_convention var
  secret_naming_convention = module.label.env_name
  depends_on               = [module.eks]

  deletion_protection = false
}

module "s3-active-storage" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-s3-active-storage/v1.0.1"

  env_name = module.label.env_name
  app_url  = local.app_url
  tags     = merge(module.label.tags, local.prm_tags)
}

module "application-secrets" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-application-secrets/v2.0.1"

  env_name                 = module.label.env_name
  tags                     = merge(module.label.tags, local.prm_tags)
  secret_naming_convention = module.label.env_name
}

module "secret_provider_classes" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-eks-secret-provider-classes/v1.0.7"

  # The secret sync mounts these secrets, and the RDS one has no value until
  # the database is available. Installed any earlier, it waits past Helm's
  # timeout.
  depends_on = [module.eks, module.rds-postgres, module.application-secrets]
  enabled    = true

  # Owns the application namespace, so keda's create_match_namespace is false:
  # these secrets have to exist before anything that consumes them.
  namespace        = var.k8s_namespace
  create_namespace = true

  cluster_name          = module.eks.eks_cluster_name
  secret_store_role_arn = module.eks.secrets_csi_irsa_role_arn

  # Kubernetes Secret names the platform chart consumes. Namespaced, so no
  # match- prefix. These are the names the chart README uses.
  k8s_api_secret_name         = "api-secrets"
  k8s_owning_user_secret_name = "owning-user-credentials"
  k8s_rds_pg_secret_name      = "postgres-credentials"

  chart_version = "0.6.0"

  # No dockerconfig Secret: the platform is installed by the Distr agent, which
  # injects its own pull secret for registry.snicketlabs.io. For a plain helm
  # install instead, set docker_enabled = true, set
  # docker_secret_name = "snicketlabs-docker-secret", and add that name to
  # hand_created_secret_names on module.eks.
  docker_enabled = false

  # The hand-created Honeybadger key; tf-dt-eks grants access by name. Set
  # honeybadger_enabled = false to run without error tracking and skip it.
  honeybadger_secret_name = "snicketlabs-honeybadger-secret"

  api_secret_name    = module.application-secrets.api_secret_name
  user_secret_name   = module.application-secrets.user_secret_name
  rds_pg_secret_name = module.rds-postgres.rds_pg_secret_name
}

module "keda" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=generic/tf-hosted-modules/tf-dt-keda/v1.0.7"

  # secret_provider_classes creates the application namespace KEDA installs
  # into (create_match_namespace = false below).
  depends_on              = [module.eks, module.secret_provider_classes]
  enabled                 = var.install_helm_charts
  install_crds_separately = false
  create_match_namespace  = false
  application_namespace   = var.k8s_namespace
}
