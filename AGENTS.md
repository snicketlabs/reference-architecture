# Instructions for AI agents

You are helping someone install the Snicket Labs platform in their own AWS
account. This file says what to confirm with them, and when to stop. The steps
themselves are in [README-aws.md](./README-aws.md).

It covers AWS, with the platform installed by the Distr deployment agent. For
Google Cloud, start from [README-gcp.md](./README-gcp.md).

## Rules

1. **A default is not an answer.** The defaults in `variables.tf` and
   `example.tfvars` are placeholders or starting points. Confirm every item in
   the checklist below before you run `terraform plan`.
2. **Do not infer answers from the machine.** `AWS_REGION`, existing
   certificates, DNS zones and other environments in the account are useful
   suggestions. Say where a suggestion came from and ask.
3. **Ask for what only they have.** Never guess, search for, or reuse
   credentials, API keys or tokens.
4. **Stop for approval** before every `terraform apply`, before creating
   anything in Distr, and before running the install. Show what will be created
   and that it costs money.
5. **Never print a secret**, or write one to a file that could be committed.

## First question: who creates the deployment in Distr?

Distr is how the platform is installed and upgraded. Either Snicket Labs or the
customer can create the deployment in it. **Ask which was agreed. Do not
assume**, even if you find a Distr token in your environment. If the customer
does not know, ask them to check with Snicket Labs.

| | Snicket Labs creates it | The customer creates it |
|---|---|---|
| Distr login and token | Not needed | Needed, see below |
| Licence | Snicket Labs adds it | Ask for its name, see below |
| After the apply | The customer sends Snicket Labs the configuration | You create the deployment with the customer's token |
| Install link | **Snicket Labs shares it with the customer** | You get it from Distr |
| Running the install | You, once the customer has the link | You |

The infrastructure steps are the same either way.

## Before you start: things only the customer can do

Tell them about these first. Each one can hold up the install.

### Always

- **Get the Honeybadger API key.** Snicket Labs sends it. It must be in AWS
  Secrets Manager before the apply.
- **Have a domain and a certificate.** The certificate must be `ISSUED` in ACM,
  in the region they deploy to.

You do not need a registry token. The deployment agent brings its own.

### Only if the customer creates the deployment

- **Log in to Distr.** Snicket Labs emails them a login for
  <https://deploy.snicketlabs.io>. They log in themselves and create an access
  token with read/write access under **Settings → Access tokens**. Ask them to
  set it as `DISTR_TOKEN` in your shell, not to paste it into the chat.
- **Get the licence name.** Snicket Labs creates a licence for this deployment in
  Distr and tells the customer its name, such as `ACME_PROD`. Ask for the name
  before you create the deployment, and pass it to the values module as
  `licence_name` (see [After the apply](#if-the-customer-creates-the-deployment)).
  Distr fills in the licence when it deploys. Use the exact
  name: one that does not exist makes the deployment fail. Check the licence's
  products and end date with the customer. If they have no licence yet, ask them
  to request one from Snicket Labs.

## Confirm with the customer before `terraform plan`

Ask in one go, with a suggestion for each. Then show the finished table and get
a clear yes.

### Hard to change later

Changing these after the apply means rebuilding some or all of the environment.

| Ask | Variable | If nobody answers |
|---|---|---|
| Which AWS account? Show them the account ID you are logged in to. | none | It builds in whichever account is active |
| Which region and availability zone? | `region`, `availability_zone_name` | `us-east-1` |
| What should the environment be called? Show the full name it produces. | `env_use`, `env_id`, `env_region`, `env_additional_id` | No safe default |
| Which network range? Does it overlap anything they will peer or connect by VPN? | `cidr` | `10.25.0.0/16` |
| Should the deployment agent be cluster-scoped or namespace-scoped? Namespace-scoped means they supply their own Prometheus. | set when the deployment is created in Distr | Cluster-scoped, which is `cluster-admin` |

### Domain and access

| Ask | Variable | If nobody answers |
|---|---|---|
| What exact hostname will users open? | `external_domain` | A placeholder that is **not theirs** |
| Which certificate covers it? Check that it is `ISSUED`, in the right region, and matches the hostname. `*.example.com` covers `app.example.com`, not `app.eu.example.com`. | `certificate_domain` | HTTP only, with a warning |
| Who will create the DNS record? | none | Nobody can reach the platform |
| Who should be able to reach it: the internet, listed networks, or the VPC only? | `load_balancer_type`, `load_balancer_ip_ranges` | **The whole internet** |
| Can Snicket Labs support reach it? | `snicket_labs_remote_lb_access` | Yes |
| Which IAM roles or SSO permission sets get cluster admin? Include the one running Terraform, or the apply fails. | `admin_access_role_names`, `admin_access_sso_permission_set_names` | Nobody |

### Size

There is no cluster size to choose: the nodes scale with demand. Ask about the
workload instead, and use the answers to suggest a database size.

| Ask | Used for |
|---|---|
| Is this a proof of concept or production? | `db.t3.medium` is for proof of concept only |
| How big is the library, and how much new material arrives each day? | `rds_instance_class`. The default is `db.m5.xlarge` |
| How many materials should process at once? | `materials_at_once` in the values module. The default is 5. If Snicket Labs creates the deployment, send them the answer |
| Is there a budget or a limit on spend? | Scaling adds nodes, so busy periods cost more |

Then check that the account can scale that far. Compare the quota
"Running On-Demand Standard instances" with what is already in use:

```bash
aws service-quotas get-service-quota --region "$AWS_REGION" \
  --service-code ec2 --quota-code L-1216C47A --query 'Quota.Value'
```

If the customer is unsure about size, do not choose for them. Suggest the
default, say why, and point them to
[Deployment Sizing Options](./docs/deployment-sizing.md) or Snicket Labs.

### The platform's first user

| Ask | Used for |
|---|---|
| Name, email and organisation of the first administrator? | The `owning_user_*` inputs of the values module. They are stored in Distr. If Snicket Labs creates the deployment, send them the answer |

## Show this before you apply

Fill it in, show it, and wait for a yes.

| Setting | Value | Who decided |
|---|---|---|
| Who creates the deployment in Distr | | |
| AWS account and region | | |
| Environment name | | |
| Network range | | |
| Hostname and certificate | | |
| Who can reach it | | |
| Cluster admins | | |
| Database size | | |
| Materials at once | | |
| Licence name, products and end date (only if the customer creates the deployment) | | |
| Agent scope | | |

"Who decided" is either **customer** or **default, accepted by customer**. If you
would have to write "assumed", ask.

## After the apply

### If Snicket Labs creates the deployment

1. Run `terraform output -json > platform-outputs.json`. It holds names and
   endpoints, not secrets.
2. Ask the customer to send it to Snicket Labs, with the hostname, the agent
   scope, a contact email, and their answers on materials at once and the first
   administrator.
3. **Stop and wait.** Do not create anything in Distr. Snicket Labs creates the
   deployment and shares an install link with the customer.
4. When the customer has the link, create the namespace if it does not exist,
   get their approval, and run the install.

### If the customer creates the deployment

1. Create the platform values with the
   [`tf-dt-platform-values`](https://github.com/ad-signalio/terraform-utils/tree/main/aws/tf-hosted-modules/tf-dt-platform-values)
   module. Do not write them by hand. Save the outputs from the directory you
   applied, then download the module into a new, empty directory:

   ```bash
   terraform output -json > ~/platform-outputs.json
   mkdir ~/platform-values && cd ~/platform-values
   terraform init -from-module="git::https://github.com/ad-signalio/terraform-utils.git?ref=aws/tf-hosted-modules/tf-dt-platform-values/v1.0.0"
   ```

   Set its inputs in `terraform.tfvars` from the answers above: `outputs_file`,
   `domain`, `region`, `licence_name`, `materials_at_once` and `owning_user_*`.
   If the agent is namespace-scoped, also set `monitoring_enabled = false`. Then
   run `terraform apply`, which only writes `values.yaml`.
2. Show the customer `values.yaml`, and get their approval.
3. Create the deployment in Distr with their token. Leave any existing
   deployments alone.
4. Get the install link from Distr, create the namespace if it does not exist,
   and run the install.

Either way, the install link carries a one-time secret. Treat it like a
password: do not print it, save it to a file in the repository, or put it in a
ticket.

Then check that the site loads over HTTPS, the pods in the platform's namespace
are running, and **Admin → Licence** shows the licence as applied.
