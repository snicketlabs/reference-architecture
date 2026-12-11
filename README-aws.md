# Snicket Labs Reference Architecture - AWS

## Overview

A Terraform-based reference architecture for deploying the Snicket Labs system on **Amazon EKS**. It provisions an AWS environment suitable for running the platform including Kubernetes cluster, database, object storage, secrets, autoscaling, and load balancing - onto which the platform helm chart is installed.

> **Important Note**: This reference architecture is intended as a **guide and starting point**. You may adapt it to work with your existing infrastructure, including existing EKS clusters, VPCs, or other AWS resources. The architecture is modular and can be customized to integrate with your current setup rather than creating everything from scratch.

## Contents
- [Architecture Overview](#architecture-overview)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Secrets Management](#secrets-management)
- [Utilising ASCP Quick Start](#utilising-ascp-quick-start)
- [Prerequisites: Manually created secrets](#prerequisites-manually-created-secrets)
- [What this reference architecture does NOT include](#what-this-reference-architecture-does-not-include)
- [Configuration](#configuration)
- [Load balancer exposure](#load-balancer-exposure)
- [Network policy enforcement](#network-policy-enforcement)
- [Terraform State](./docs/terraform-state.md)
- [Deployment Sizing Options](./docs/deployment-sizing.md)
- [Event Driven Autoscaling (KEDA)](./docs/keda.md)
- [Assisted self-managed deployment](https://portal.snicketlabs.io/docs/platform/distr)

## Architecture Overview

This reference architecture deploys a complete AWS infrastructure stack including:

- **Amazon EKS Cluster** - Managed Kubernetes in EKS Auto Mode, where AWS provisions and scales the nodes. There are no managed node groups to size
- **VPC & Networking** - Public and private subnets across two availability zones, a single NAT gateway for outbound traffic, and an S3 gateway endpoint
- **RDS PostgreSQL** - Managed PostgreSQL, Multi-AZ by default
- **S3 Storage** - Object storage with public access blocked and CORS for the application URL, encrypted at rest with S3's default encryption
- **IAM Roles & Policies** - Least-privilege access controls, using IAM roles for service accounts (IRSA)
- **Load Balancing** - An Application Load Balancer from EKS Auto Mode's built-in load balancer controller
- **KEDA** - Event-driven autoscaler for Kubernetes workloads
- **Monitoring & Logging** - CloudWatch integration and observability stack

The platform chart runs its jobs on GoodJob, which keeps its queue in RDS. There is no shared storage (EFS).

![AWS infrastructure built by the reference architecture: a VPC across two availability zones, an Application Load Balancer in the public subnets (the default), EKS Auto Mode nodes and RDS PostgreSQL in the private subnets, a single NAT gateway, and an S3 gateway endpoint](./docs/images/aws-infrastructure.svg)

Everything that runs sits in the private subnets. By default the load balancer is the only thing in the public subnets; with `load_balancer_type = "internal"` it moves into the private subnets too, and nothing outside the VPC (or what you have peered or VPN'd to it) can reach it. See [Load balancer exposure](#load-balancer-exposure). Outbound traffic leaves through one NAT gateway, so if its availability zone has an outage, outbound connections stop until it recovers. S3 traffic uses the gateway endpoint and does not pass through the NAT gateway. The database keeps a synchronous standby in the second zone.

## Prerequisites

Before using this reference architecture, ensure you have:

- **AWS CLI** (v2.0+) configured with appropriate permissions
- **Terraform** (v1.13+) installed
- **kubectl** (v1.35+, within one minor version of the cluster) for Kubernetes cluster management
- **Helm** (v3.0+) for package management
- **Git** for version control
- **jq** for the output commands in the Quick Start
- **An ACM certificate** for the domain you will serve on, already `ISSUED`, in the
  region you deploy to. Pass its domain as `certificate_domain` (a wildcard such
  as `*.example.com` works). A certificate from another provider works once
  imported into ACM. `terraform plan` fails if the domain matches no ISSUED
  certificate. Leave it empty only if TLS ends before the load balancer
  (CloudFront, a CDN or your own proxy): the load balancer then serves HTTP only,
  and `plan` warns.

Check them with `scripts/check-prerequisites.sh`. It prints `True: continue`, or
lists what is missing or too old along with the commands to install or upgrade
it on your machine (macOS with Homebrew, or Linux). It prints the commands but
never runs them:

```bash
./scripts/check-prerequisites.sh
```

### Setting up the AWS CLI

Every command in this guide uses whichever AWS credentials and region your shell
points at. If you have not used the AWS CLI with this account before, follow
AWS's own guides first:

- [Install the AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
- [Configure it for IAM Identity Center (SSO)](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html) — recommended
- [Configure it with access keys](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-files.html) — if you cannot use SSO

Then, in every terminal you deploy from, select the profile and region before
running anything else:

```bash
export AWS_PROFILE=<your-profile>   # the profile name from ~/.aws/config
export AWS_REGION=<your-region>     # e.g. eu-west-2; use the same region throughout
aws sso login                       # only if the profile uses SSO
aws sts get-caller-identity         # confirms which account and role you are using
```

If `aws sts get-caller-identity` shows the wrong account, stop and fix the
profile: Terraform will create resources wherever these credentials point.

### Provider Version Requirements

This reference architecture requires the following provider versions (as defined in `environments/aws/example/infrastructure/provider.tf`):

| Provider | Minimum Version | Purpose |
|----------|----------------|---------|
| **Terraform** | `>= 1.13` | Infrastructure as Code platform |
| **AWS** | `>= 5.70` | AWS resource management and EKS/VPC/RDS operations |
| **Kubernetes** | `>= 2.20` | EKS cluster management and resource provisioning |
| **Helm** | `>= 2.9` | Kubernetes package management (KEDA, secrets sync) |
| **Random** | `>= 3.1` | Secure random value generation for resources |

These versions ensure compatibility with all infrastructure modules and provide access to the latest AWS EKS features and security improvements.

### Required AWS Permissions

Your AWS credentials must have permissions for:
- EKS cluster creation and management
- VPC and networking resources
- IAM role and policy management (including iam:PassRole)
- S3 bucket operations
- RDS instance management
- CloudWatch and logging services

#### Check your permissions before you start

Run `scripts/check-aws-permissions.sh` with the credentials you will deploy with. It asks IAM to simulate the create, delete and tag actions the state bucket and the environment need, without creating anything:

```bash
AWS_PROFILE=<your-profile> ./scripts/check-aws-permissions.sh
```

It prints `True: continue`, or `False: you need these permissions` followed by each missing action. The check itself needs `iam:SimulatePrincipalPolicy` (and `iam:GetRole` when using SSO or an assumed role). Actions are simulated against `Resource: "*"`, so a policy scoped to specific resources can be reported as missing.

**We recommend using AWS SSO IAM roles rather than IAM users using static credentials**

Please see comments in `main.tf` if you choose to use static credentials as a user instead of iam roles for AWS EKS authentication.

Sample wide-permission IAM policy (for testing only — use least-privilege in production):

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "WideServicePermissions",
            "Effect": "Allow",
            "Action": [
                "eks:*",
                "ec2:*",
                "iam:*",
                "s3:*",
                "rds:*",
                "logs:*",
                "cloudwatch:*",
                "elasticloadbalancing:*",
                "autoscaling:*",
                "route53:*",
                "secretsmanager:*",
                "kms:*",
                "ssm:*",
                "sts:*"
            ],
            "Resource": "*"
        }
    ]
}
```

### ⚠️ WARNING — Highly permissive policy

**This policy is highly permissive.** Grant only the minimum required permissions for production environments and prefer scoped policies and role separation.

Recommended actions:
- Use least-privilege IAM policies tailored to each service
- Split responsibilities into separate roles (e.g., admin, deploy, runtime)
- Apply permission boundaries, SCPs, or session policies where possible
- Regularly audit IAM activity and rotate credentials
- Restrict use of wide wildcard actions and avoid Resource="*" in production
- Use a restrictive policy for production and a broader one only for short-lived testing

## Quick Start

The deployment happens in this order. Each step below says which directory to
run it from; every path is relative to the root of the repository.

- Create a state bucket (`initial-state/aws/`) — once per account
- Create your environment directory (`environments/aws/your-company-name/infrastructure/`)
- Apply it in **two stages**: AWS infrastructure first, then the Kubernetes resources
- Read the outputs and send them to us

1. **Clone the repository**
   ```bash
   git clone https://github.com/snicketlabs/reference-architecture.git
   cd reference-architecture
   ```

   > **Keeping the Terraform in your own repository?** The example only refers to
   > modules by their full git URL, so its directories can be copied anywhere
   > without breaking. From the root of this repository, with `YOUR_REPO` set to
   > the root of your own:
   >
   > ```bash
   > YOUR_REPO=~/src/your-infra-repo
   > mkdir -p "$YOUR_REPO/snicketlabs/state" "$YOUR_REPO/snicketlabs/infrastructure"
   > cp -R initial-state/aws/example/.                 "$YOUR_REPO/snicketlabs/state/"
   > cp -R environments/aws/example/infrastructure/.   "$YOUR_REPO/snicketlabs/infrastructure/"
   > cp scripts/check-prerequisites.sh scripts/check-aws-permissions.sh "$YOUR_REPO/snicketlabs/"
   > ```
   >
   > Then follow the steps below in those directories instead of the ones named.

2. **Create the state bucket**

   Bring your own remote state store, or create an S3 bucket for it from
   `initial-state/aws/`. Full detail is in [Terraform State](./docs/terraform-state.md); in short:

   ```bash
   cd initial-state/aws
   cp -r example your-company-name
   cd your-company-name
   vim main.tf        # set a globally unique bucket name
   vim providers.tf   # replace "select-region" with your region, e.g. eu-west-2
   terraform init
   terraform apply
   cd ../../..        # back to the repository root
   ```

3. **Create environment directory**
   ```bash
   mkdir -p environments/aws/your-company-name
   cp -r environments/aws/example/infrastructure environments/aws/your-company-name/infrastructure
   cd environments/aws/your-company-name/infrastructure
   ```

4. **Configure variables**

   Run these from `environments/aws/your-company-name/infrastructure/`, where the previous step left you:
   ```bash
   # Copy the example .tfvars file and edit it with your specific values
   cp ../../example/example.tfvars your-company-name.tfvars
   vim your-company-name.tfvars
   # Edit the backend.tf to use your state bucket and statefile
   vim backend.tf
   ```

5. **Configure backend and remote state**

   Edit `environments/aws/your-company-name/infrastructure/backend.tf` to use your state bucket and statefile:
   ```hcl
   terraform {
     backend "s3" {
       bucket       = "my-s3-bucket"
       key          = "environments/aws/your-company-name/infrastructure/s3/terraform.tfstate"
       region       = "your-region"
       use_lockfile = true
       encrypt      = true
     }
   }
   ```

6. **Initialize and deploy**

   > **This is a two-stage apply.** A single `terraform apply` on a new
   > environment fails. This architecture manages both AWS resources and
   > Kubernetes resources (storage classes, ingress, KEDA) in a single Terraform
   > configuration, and the Kubernetes provider cannot authenticate until the EKS
   > cluster exists. Stage 1 creates the cluster; stage 2 creates everything
   > inside it. Later applies, once both stages have run, are a single
   > `terraform apply -var-file="your-company-name.tfvars"`.

   Run all of this from `environments/aws/your-company-name/infrastructure/`.

   **Stage 1 — AWS infrastructure** (EKS cluster, VPC, RDS, S3, IAM):

   `create_compute_dependent_addons=false` holds back the metrics-server add-on. It is a Deployment that Terraform waits on until it is healthy, and stage 2 creates it.

   ```bash
   terraform init
   terraform apply -var-file="your-company-name.tfvars" \
     -var create_compute_dependent_addons=false \
     -target=module.vpc \
     -target=module.eks \
     -target=module.iam_role_for_service_account \
     -target=module.rds-postgres \
     -target=module.s3-active-storage \
     -target=module.application-secrets
   ```

   **Between the stages — create the Honeybadger secret.** Stage 2 installs the
   secret sync, which waits for `snicketlabs-honeybadger-secret` to exist in AWS
   Secrets Manager. If it is missing, the sync pod never starts and stage 2 fails
   after about ten minutes with `timed out waiting for the condition`. We send
   you the Honeybadger API key securely; create the secret now, in the same
   account and region as the cluster:

   ```bash
   read -rs -p "Honeybadger API key: " HB_API_KEY; echo

   aws secretsmanager create-secret --region "$AWS_REGION" \
     --name snicketlabs-honeybadger-secret \
     --description "Honeybadger API key" \
     --secret-string "$HB_API_KEY"
   ```

   Keep the name. `hand_created_secret_names` in `main.tf` grants the sync read
   access to it, and `module.secret_provider_classes` reads it by the same name;
   leave both as they are for a quick start. No registry credentials are needed:
   the platform is installed by our deployment agent, which brings its own. More
   detail in [Manually created secrets](#prerequisites-manually-created-secrets).

   > **Installing the platform with `helm` yourself, without our deployment
   > agent?** Then the cluster needs registry credentials of its own. Before
   > stage 2, follow
   > [Installing without the deployment agent](#installing-without-the-deployment-agent):
   > three changes to `main.tf` and a second secret.

   **Stage 2 — Kubernetes resources** (secret sync, storage classes, ingress, KEDA, network policy enforcement):
   ```bash
   terraform apply -var-file="your-company-name.tfvars"
   ```

   Terraform reaches the cluster with its own credentials, so neither stage needs
   a kubeconfig. To use `kubectl` yourself afterwards, add the cluster to your
   kubeconfig. The cluster name is in the Terraform outputs (this also uses `jq`;
   without it, look for `cluster_name` in `terraform output eks_cluster_details`):
   ```bash
   aws eks update-kubeconfig --region "$AWS_REGION" \
     --name "$(terraform output -json eks_cluster_details | jq -r .cluster_name)"
   kubectl get nodes
   ```

7. **Read the outputs**

   The outputs hold the names and endpoints the platform is installed against.
   Run these from the same directory:

   ```bash
   terraform output                                   # list every output
   terraform output active_storage_bucket_name        # read one
   terraform output -json > platform-outputs.json     # everything, as a file to send us
   ```

   `platform-outputs.json` contains names, endpoints and identifiers, not
   secrets, and is what we ask for to prepare your installation. See
   [Assisted self-managed deployment](https://portal.snicketlabs.io/docs/platform/distr).
   Plain `terraform output` shows `database_username` as `<sensitive>`; the
   `-json` form includes it.

> **Sizing, state, and autoscaling:** see [Deployment Sizing Options](./docs/deployment-sizing.md), [Terraform State](./docs/terraform-state.md), and [Event Driven Autoscaling (KEDA)](./docs/keda.md).

### Environment Directory Structure

Each environment contains:

```
your-environment/
├── backend.tf           # Terraform state backend configuration
├── main.tf              # Main infrastructure resources
├── outputs.tf           # Outputs useful info for deploying the platform helm chart
├── provider.tf          # AWS, Kubernetes, and Helm providers
├── variables.tf         # Variable definitions
└── your-env.tfvars      # Environment-specific values
```

## Secrets Management

The reference implementation use AWS Secrets Manager with the [AWS ASCP Provider](https://docs.aws.amazon.com/secretsmanager/latest/userguide/ascp-eks-installation.html) installed as an EKS add on. 

The current infrastructure has secret creation "baked in" at different stages.

This will:
- [Create an IAM policy](https://github.com/ad-signalio/terraform-utils/blob/main/aws/tf-hosted-modules/tf-dt-eks/iam.tf) to allow access to specific secrets (the hand-created ones named in `hand_created_secret_names`, and secrets beginning with your chosen secret naming convention)
- Inject the [RDS config details](https://github.com/ad-signalio/terraform-utils/blob/main/aws/tf-hosted-modules/tf-dt-rds-pg/main.tf) into a secret in AWS Secrets Manager after creation
- Create and inject [Owning User Credentials](https://github.com/ad-signalio/terraform-utils/blob/main/aws/tf-hosted-modules/tf-dt-application-secrets/main.tf) (the credentials you will log in to the product with). The user name will be the email you specify in the `owning_user_email` variable. Password will be auto generated and stored. See [Owning user password](#owning-user-password).
- Create and inject [API secrets](https://github.com/ad-signalio/terraform-utils/blob/main/aws/tf-hosted-modules/tf-dt-application-secrets/main.tf) (necessary for the code to run) into a secret in AWS Secrets Manager after creation

### Owning user password

The first user's password is generated by Terraform, not by the platform chart:

1. `tf-dt-application-secrets` generates it and stores it in AWS Secrets
   Manager, in a secret whose name starts with
   `<secret_naming_convention>-user-password` (the `user_secret_name` output).
2. The secret sync copies it into the Kubernetes Secret
   `owning-user-credentials`, under the key `password`.
3. The platform chart reads that Secret. This is why the values file sets
   `owningUser.secret.generate: false`: the Secret already exists, so the chart
   must not create its own.

Read it from the cluster:

```bash
kubectl get secret owning-user-credentials -n snicketlabs \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

or from Secrets Manager:

```bash
aws secretsmanager get-secret-value \
  --secret-id "$(terraform output -raw user_secret_name)" \
  --query SecretString --output text | jq -r .password
```

**Who can read it.** The password is held in three places: the Kubernetes
Secret, the Secrets Manager secret, and the Terraform state (as a
`random_password` value). Anyone with access to any of them can read it. If
someone else ran the Terraform for you, they can read it too. Sign in and
change the password straight after the first install.

## Utilising ASCP Quick Start

In order to get the necessary secrets for the platform quickly, we have created an _optional_ helm chart, `secrets-configuration-aws`, published to our chart repository:

```bash
helm repo add snicketlabs https://snicketlabs.github.io/helm-charts
helm repo update
helm install secrets-configuration snicketlabs/secrets-configuration-aws -n snicketlabs
```

The chart creates several Kubernetes SecretProviderClass resources that integrate with AWS Secrets Manager, allowing the platform to securely access secrets stored in AWS without embedding them in the application code or Kubernetes manifests. It also creates a service account that will utilise the IAM role created [here](https://github.com/ad-signalio/terraform-utils/blob/main/aws/tf-hosted-modules/tf-dt-eks/iam.tf).

See the [chart source and README](https://github.com/snicketlabs/helm-charts/tree/main/charts/secrets-configuration-aws) for the full configuration reference.

## Prerequisites: Manually created secrets 

You **must** create the Honeybadger secret in AWS Secrets Manager by hand,
after the stage 1 apply and before stage 2. The [Quick Start](#quick-start) has
the command. Snicket Labs sends you the value securely.

| Secret | Contents | Needed |
|---|---|---|
| `snicketlabs-honeybadger-secret` | The Honeybadger API key as plain text, not JSON | Always, unless you turn error tracking off with `honeybadger_enabled = false` on `module.secret_provider_classes` |
| `snicketlabs-docker-secret` | Pull credentials for `registry.snicketlabs.io`, as a complete `.dockerconfigjson` document | Only when installing without our deployment agent. See [Installing without the deployment agent](#installing-without-the-deployment-agent) |

Create them in the region the cluster runs in.

If you use other names, change them in both places in `main.tf`:
`hand_created_secret_names` on `module.eks`, which grants read access, and
`docker_secret_name` / `honeybadger_secret_name` on
`module.secret_provider_classes`, which reads them.

The secret sync turns these, and the secrets Terraform creates, into the
Kubernetes Secrets the platform chart reads: `api-secrets`,
`owning-user-credentials`, `postgres-credentials` and `honeybadger-api-key`,
plus `dockerconfig` when `docker_enabled = true`.

> **Applied an earlier version of this example?** It named these
> `match-docker-secret` and `match-honeybadger-secret`, and synced into
> `match-`-prefixed Kubernetes Secrets. Before applying this version, either
> create copies of the two hand-made secrets under the new names, or keep the
> old names by setting `hand_created_secret_names` (on `module.eks`) and
> `docker_secret_name`, `honeybadger_secret_name` and the `k8s_*_secret_name`
> inputs (on `module.secret_provider_classes`) back to their `match-` values.
> Either way, check that your platform chart values point at the Secret names
> you end up with.

### Installing without the deployment agent

The example assumes our deployment agent installs the platform. The agent
authenticates to `registry.snicketlabs.io` itself, so the example sets
`docker_enabled = false` and creates no registry credentials. If you install the
platform chart with `helm` yourself instead, the cluster needs them, and the
secret sync can provide them as a Kubernetes Secret called `dockerconfig`. Do
this before the stage 2 apply. If you have already run it, do it and apply
again.

1. **Get an access token.** Log in to `https://deploy.snicketlabs.io` with the
   account we give you, and generate a token under **Settings → Access tokens**.
   It is the registry password; the username is not checked.

2. **Turn the docker secret back on in `main.tf`.** On `module.secret_provider_classes`:

   ```hcl
   docker_enabled     = true
   docker_secret_name = "snicketlabs-docker-secret"
   ```

   and on `module.eks`, so the secret sync may read it:

   ```hcl
   hand_created_secret_names = ["snicketlabs-docker-secret", "snicketlabs-honeybadger-secret"]
   ```

   All three are needed. With the first but not the last, the sync is refused
   access and stage 2 times out.

3. **Create the secret** in the cluster's account and region (needs
   [`jq`](https://jqlang.org/download/)). It holds a complete
   `.dockerconfigjson` document for `registry.snicketlabs.io`:

   ```bash
   REG_USER=token   # not checked by the registry
   read -rs -p "Access token: " REG_TOKEN; echo

   aws secretsmanager create-secret --region "$AWS_REGION" \
     --name snicketlabs-docker-secret \
     --description "registry.snicketlabs.io pull credentials (dockerconfigjson)" \
     --secret-string "$(jq -cn --arg u "$REG_USER" --arg p "$REG_TOKEN" \
       '{auths:{"registry.snicketlabs.io":{username:$u,password:$p,auth:("\($u):\($p)"|@base64)}}}')"
   ```

   Check it; this should print `["registry.snicketlabs.io"]`:

   ```bash
   aws secretsmanager get-secret-value --region "$AWS_REGION" \
     --secret-id snicketlabs-docker-secret --query SecretString --output text | jq '.auths|keys'
   ```

4. **Run the stage 2 apply.** The secret sync then creates `dockerconfig` in
   the platform namespace:

   ```bash
   kubectl get secret dockerconfig -n snicketlabs
   ```

5. **Point the platform chart at it** in your values file:

   ```yaml
   imagePullSecrets:
     - name: dockerconfig
   ```

   See [Image pull secrets](https://github.com/snicketlabs/helm-charts/blob/main/charts/platform/README.md#image-pull-secrets)
   in the chart README, including the `helm registry login` you need before
   pulling the chart.

When the token is rotated, update the secret with
`aws secretsmanager put-secret-value` using the same `--secret-string`, then
restart the `secret-syncer` Deployment so the Kubernetes Secret picks it up.

## What this reference architecture does NOT include

- External DNS installation

You may use your own DNS solution by manually pointing a DNS CNAME at the Load Balancers DNS address once the platform helm chart is installed and configured. See the Helm Chart [Readme](https://github.com/snicketlabs/helm-charts/blob/main/charts/platform/README.md#dns) for more information. 

Optionally if you have a domain in Route53 you can may use our module to install [External DNS](https://kubernetes-sigs.github.io/external-dns/) onto the EKS cluster to create DNS entries for you.

Add the following to `infrastructure/main.tf`
```hcl
module "external_dns_iam" {
  source = "git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-eks-aws-external-dns-ctrlr-iam/v1.0.0"

  oidc_provider_arn = module.eks.eks_cluster.oidc_provider_arn
  env_name          = module.label.env_name
  domain_name       = "your-base-domain"
  use_name_prefix   = true
}
```

This will create the IAM role and corresponding service account to assume the role to allow record management in route 53. 


```bash 
helm repo add external-dns https://kubernetes-sigs.github.io/external-dns/
vi external-dns-config.yaml
env:
 - name: AWS_DEFAULT_REGION
   value: 
provider:
  name: aws
serviceAccount:
  create: false
  name: external-dns

helm upgrade --install external-dns external-dns/external-dns  -n kube-system -f external-dns-config.yaml
```

- Domain and certificate management

It is recommended you bring your own domain, and manage your own certificates. For a quick start, we would recommend registering and managing a domain in Route53. The certificate itself must be in ACM before you apply: see `certificate_domain` in [Key Variables](#key-variables).

- SMTP creation

The platform will send password reset links and notifications to users via email if configured with SMTP credentials. This can be done with an SMTP username and password as kubernetes secrets and configured later when the helm chart is installed. 

If however an STMP service is required AWS SES can be used to provide SMTP credentials, we have not included this in the example `main.tf`.  

## Configuration

### Key Variables

| Variable | Description | Default | Example |
|----------|-------------|---------|---------|
| **Environment Naming** |
| `env_id` | Your company or project identifier, used to name all resources | - | `acme`, `my-company` |
| `env_use` | Use case for the environment | - | `prod`, `staging`, `test` |
| `env_region` | Short region identifier appended to resource names | - | `us1`, `eu1` |
| `env_additional_id` | Optional extra identifier (e.g. sizing suffix) | `""` | `sm`, `lg` |
| **AWS Configuration** |
| `region` | AWS region | `us-east-1` | `us-west-2`, `eu-west-1` |
| `availability_zone_name` | Specific AZ for single-zone resources | - | `us-east-1a` |
| `cidr` | VPC CIDR block | `10.25.0.0/16` | `10.0.0.0/16` |
| **Database Configuration** |
| `rds_instance_class` | RDS PostgreSQL instance class | `db.t3.small` | `db.t3.medium`, `db.r5.large` |
| `rds_allocated_storage` | Initial allocated storage in GB for RDS | `20` | `50`, `100` |
| `rds_max_allocated_storage` | Maximum storage in GB RDS autoscaling can grow to | `100` | `200`, `500` |
| **Application Configuration** |
| `external_domain` | Application domain | `example.sbox.as-priv.net` | `app.example.com` |
| `certificate_domain` | Domain of the ISSUED ACM certificate the load balancer serves HTTPS with, in the same region. Empty means HTTP only, for TLS that ends before the load balancer; `plan` warns. | `""` | `*.example.com` |
| `k8s_namespace` | Kubernetes namespace | `snicketlabs` | `snicketlabs` |
| **EKS Configuration** |
| `admin_access_role_names` | Names of pre-existing IAM roles to grant EKS cluster admin access. See [EKS Admin Access](#eks-admin-access). | `[]` | `["Infra", "DevOps"]` |
| `admin_access_sso_permission_set_names` | Names of pre-existing SSO permission sets to grant EKS cluster admin access. See [EKS Admin Access](#eks-admin-access). | `[]` | `["infra", "developer"]` |
| `kubernetes_version` | EKS control plane version. EKS upgrades one minor version at a time, so raise it one step per apply. | `1.36` | `1.35` |
| `ascp_addon_version` | AWS Secrets Store CSI Driver Provider (ASCP) add-on version. Pinned, unlike the other add-ons. | `v3.1.3-eksbuild.1` | `v3.1.4-eksbuild.1` |
| `create_compute_dependent_addons` | Create the metrics-server add-on. Set to `false` only for the stage-1 apply; see [Quick Start](#quick-start). | `true` | `false` |
| **Load Balancer Exposure** |
| `load_balancer_type` | Whether the load balancer faces the internet or only your VPC. See [Load balancer exposure](#load-balancer-exposure). | `internet-facing` | `internal` |
| `load_balancer_ip_ranges` | CIDRs allowed to reach the load balancer. See [Load balancer exposure](#load-balancer-exposure). | `["0.0.0.0/0"]` | `["203.0.113.0/24"]` |
| `snicket_labs_remote_lb_access` | Admit the Snicket Labs support address alongside your own ranges. See [Load balancer exposure](#load-balancer-exposure). | `true` | `false` |
| **Feature Configuration** |
| `install_helm_charts` | Enable installation of Helm charts (KEDA, LB Controller) | `true` | `false` |

### EKS Admin Access

Two variables control which AWS identities are granted `AmazonEKSClusterAdminPolicy` on the EKS cluster:

| Variable | Type | Purpose |
|----------|------|---------|
| `admin_access_role_names` | `list(string)` | Names of existing IAM roles to grant cluster admin access |
| `admin_access_sso_permission_set_names` | `list(string)` | Names of existing AWS SSO permission sets to grant cluster admin access |

**These roles and permission sets must already exist in your AWS account.** This reference architecture does not create them — it only grants them EKS cluster admin access. You are responsible for creating them via your own Terraform, the AWS console, or other IAM tooling.

> **Important:** If neither variable is set, no EKS admin access entries are configured and you will have no `kubectl` access to the cluster. The first `terraform apply` (Stage 1 — AWS infrastructure) will succeed, but without working `kubectl` credentials the second apply (Stage 2 — Kubernetes resources) will fail. You must populate at least one of these variables before running Stage 2.

```hcl
# Grant access to an IAM role (must already exist in your AWS account)
admin_access_role_names = ["Infra", "DevOps"]

# Grant access to SSO permission sets (must already exist in your AWS account)
# The reference architecture looks these up by matching AWSReservedSSO_<name>.* in the SSO path
admin_access_sso_permission_set_names = ["infra", "developer"]
```

### Example Configuration

```hcl
# your-env.tfvars

# Environment Naming (combined to form resource names, e.g. prod-acme-md-us1)
env_use           = "prod"
env_id            = "acme"
env_additional_id = "md"
env_region        = "us1"

# AWS Configuration
region                 = "us-east-1"
availability_zone_name = "us-east-1a"

# Network Configuration
cidr            = "10.25.0.0/16"
external_domain = "app.example.com"
certificate_domain = "*.example.com" # ISSUED ACM certificate in this region

# Database Configuration
rds_instance_class = "db.m5.4xlarge"

# EKS Admin Access (pre-existing roles/permission sets — see EKS Admin Access section)
admin_access_sso_permission_set_names = ["infra"]
admin_access_role_names               = ["Infra"]

# Load Balancer Exposure (see Load balancer exposure section)
load_balancer_type            = "internet-facing"
load_balancer_ip_ranges       = ["0.0.0.0/0"]
snicket_labs_remote_lb_access = true
```

## Load balancer exposure

The platform is published through an Application Load Balancer that the EKS Auto Mode
controller creates from the `IngressClassParams` this reference architecture
manages. Three variables decide who can reach it. Out of the box it is on the
internet and open to everyone, which is the right starting point for a
deployment on a domain you own with users spread across the internet, and the
wrong one if the platform should only be reachable from your own networks.

| Variable | Default | What it does |
|----------|---------|--------------|
| `load_balancer_type` | `internet-facing` | `internal` gives the load balancer private addresses only. Nothing outside the VPC — or outside what you have peered or VPN'd to it — can reach the platform at all. |
| `load_balancer_ip_ranges` | `["0.0.0.0/0"]` | The CIDRs written into the load balancer's security group. Narrow this to your own egress ranges to keep the platform on the internet but reachable only from your offices, VPN or proxy. |
| `snicket_labs_remote_lb_access` | `true` | Adds the Snicket Labs support address to that security group. |

### Upgrading from match-alb

Deployments created before the ingress module's v2.0.0 named the ingress class
and load balancer group `match-alb`; new deployments use `snicketlabs-alb`.
Renaming them on a running cluster creates a new load balancer with a new DNS
name. If your deployment already exists, keep the old name when you take this
version by uncommenting this line in `module "ingress_resources"`:

```hcl
ingress_class_name = "match-alb"
```

The `ingress_class_name` output, and the chart's `ingress.className`, follow it.

### Restricting access to your own networks

```hcl
load_balancer_type      = "internet-facing"
load_balancer_ip_ranges = [
  "203.0.113.0/24",  # London office egress
  "198.51.100.7/32", # VPN concentrator
]
```

Everything that talks to the platform has to be in this list, not just browsers —
anything calling the platform API, and any system you have integrated with it. A
range left out is a connection refused, with nothing in the application logs to
explain it, so gather them before you apply rather than after.

The terraform run prints the resulting list. Check it against what you asked for:

```bash
terraform output load_balancer_ip_ranges
```

### Taking it off the internet

```hcl
load_balancer_type = "internal"
```

The load balancer then has private addresses only and `load_balancer_ip_ranges`
narrows access further within your own network rather than from outside it. You
are responsible for the route in — VPN, Direct Connect, transit gateway or
peering — and for DNS resolving to the private address.

### Snicket Labs support access

Our support reaches customer environments from behind an egress proxy in our ops
VPC, so everything we send arrives from one address, `18.168.92.90/32` — that is
the entry to expect if you audit the load balancer's security group. With
`snicket_labs_remote_lb_access = true` that address is added to
`load_balancer_ip_ranges` for you, so restricting access to your own ranges does
not lock us out by accident. It is added only where it changes something: an
internal load balancer is not reachable from our network whatever the security
group says, and there is nothing to add when the list is already `0.0.0.0/0`.

Setting it to `false`, or choosing `internal`, means we cannot reach a failing
environment to diagnose it. Do either only once another support route is agreed
with us.

`false` on its own is not a way to shut us out. While `load_balancer_ip_ranges`
is still `["0.0.0.0/0"]` the load balancer is reachable by everyone, us
included, and the flag has denied nothing — terraform says so on apply rather
than letting you believe otherwise:

```
│ Warning: Check block assertion failed
│ snicket_labs_remote_lb_access = false denies Snicket Labs nothing while
│ load_balancer_ip_ranges allows 0.0.0.0/0 ...
```

Narrow `load_balancer_ip_ranges` to your own networks, or go `internal`, and the
flag then means what it says.

## Network policy enforcement

Kubernetes NetworkPolicies limit which traffic a pod may send and receive. EKS
Auto Mode accepts them but ignores them until a ConfigMap turns enforcement on.
Until then, a policy is stored and has no effect.

`module "network_policy"` creates that ConfigMap: `kube-system/amazon-vpc-cni`
with `enable-network-policy-controller: "true"`, as described in the
[AWS documentation](https://docs.aws.amazon.com/eks/latest/userguide/auto-net-pol.html).
It is part of stage 2 and takes effect on the running nodes within about a
minute. No nodes are replaced.

What changes:

- Pods that no NetworkPolicy selects are not affected. Their traffic is allowed,
  as before.
- Pods that a NetworkPolicy selects get only the traffic that policy allows.
  This includes the optional Snicket Labs remote access chart, whose policy
  limits its outbound traffic.

### Turning on enforcement for an existing deployment

Enforcement applies to every NetworkPolicy already in the cluster, including any
that you or a third-party chart installed earlier. Policies that were being
ignored start to block traffic.

1. List the NetworkPolicies in the cluster:

   ```bash
   kubectl get networkpolicy -A
   ```

   If the list is empty, turning on enforcement changes nothing.
2. For each policy listed, check that it allows the traffic its workload needs.
3. Run the stage 2 apply:

   ```bash
   terraform apply -var-file="your-company-name.tfvars"
   ```

If a policy blocks traffic it should allow, delete that NetworkPolicy, or fix it
and apply it again. To undo the whole change, remove `module "network_policy"`
and apply. Terraform then deletes the ConfigMap.

---

_This document covers the AWS reference architecture. For GCP, see [`README-gcp.md`](./README-gcp.md). For the repository overview, see [`README.md`](./README.md)._
