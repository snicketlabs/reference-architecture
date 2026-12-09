# For internal use. Customers should start from ../example.tfvars (see README-aws.md).
env_id                 = "example" # use your company name here
env_use                = "test"
env_region             = "us1"
env_additional_id      = "sm"
availability_zone_name = "us-east-1a"
# certificate_domain is left unset here on purpose: CI plans this file, its role
# cannot call acm:ListCertificates, and no certificate exists for a placeholder
# domain. Unset, plan warns that the load balancer is HTTP only. Set it to an
# ISSUED ACM certificate in the region when applying for real, e.g.:
# certificate_domain = "*.example.com"

# admin_access_sso_permission_set_names = [] add names of any SSO permission sets here, eg "infra", "developer" 
# admin_access_role_names = [] add names of any IAM roles here, eg "Infra"
