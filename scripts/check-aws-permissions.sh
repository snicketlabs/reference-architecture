#!/usr/bin/env bash
# check-aws-permissions.sh
#
# Checks whether the current AWS identity can deploy the AWS reference
# architecture: the Terraform state bucket (initial-state/aws) and the
# environment (environments/aws). Nothing is created; it asks IAM to simulate
# each action for your role.
#
# Prints "True: continue" (exit 0) or "False: you need these permissions"
# followed by each missing action (exit 1).
#
# Usage:  AWS_PROFILE=<profile> ./scripts/check-aws-permissions.sh
#
# Requires the AWS CLI v2 and iam:SimulatePrincipalPolicy (+ iam:GetRole when
# using SSO / assumed-role credentials).
#
# Limitations: actions are simulated against Resource "*", so a policy scoped
# to specific ARNs may be reported as missing. The list covers create, delete
# and tag actions, not every read call Terraform makes.
set -euo pipefail

ACTIONS=(
  # state bucket (initial-state) + active-storage bucket + state read/write
  s3:CreateBucket s3:DeleteBucket s3:ListBucket s3:GetObject s3:PutObject s3:DeleteObject
  s3:PutBucketVersioning s3:PutEncryptionConfiguration s3:PutBucketObjectLockConfiguration
  s3:PutBucketPublicAccessBlock s3:PutBucketPolicy s3:PutBucketCORS s3:PutBucketTagging
  # VPC
  ec2:CreateVpc ec2:DeleteVpc ec2:CreateSubnet ec2:DeleteSubnet ec2:CreateInternetGateway
  ec2:AttachInternetGateway ec2:CreateNatGateway ec2:AllocateAddress ec2:ReleaseAddress
  ec2:CreateRouteTable ec2:CreateRoute ec2:AssociateRouteTable ec2:CreateSecurityGroup
  ec2:AuthorizeSecurityGroupIngress ec2:AuthorizeSecurityGroupEgress ec2:CreateVpcEndpoint
  ec2:CreateTags ec2:DescribeAvailabilityZones ec2:DescribeVpcs ec2:DescribeSubnets
  # EKS
  eks:CreateCluster eks:DeleteCluster eks:DescribeCluster eks:ListClusters eks:TagResource
  eks:CreateAccessEntry eks:AssociateAccessPolicy eks:CreateAddon eks:CreateNodegroup
  # IAM (cluster/node/IRSA/RDS monitoring roles, OIDC provider)
  iam:CreateRole iam:DeleteRole iam:GetRole iam:ListRoles iam:TagRole iam:PassRole
  iam:CreatePolicy iam:DeletePolicy iam:AttachRolePolicy iam:DetachRolePolicy iam:PutRolePolicy
  iam:CreateOpenIDConnectProvider iam:DeleteOpenIDConnectProvider iam:CreateServiceLinkedRole
  # RDS
  rds:CreateDBInstance rds:DeleteDBInstance rds:CreateDBSubnetGroup rds:CreateDBParameterGroup
  rds:ModifyDBInstance rds:AddTagsToResource
  # Secrets Manager
  secretsmanager:CreateSecret secretsmanager:DeleteSecret secretsmanager:PutSecretValue
  secretsmanager:GetSecretValue secretsmanager:TagResource
  # KMS (EKS secrets encryption key)
  kms:CreateKey kms:CreateAlias kms:PutKeyPolicy kms:ScheduleKeyDeletion kms:TagResource
  # CloudWatch Logs (EKS + RDS log groups)
  logs:CreateLogGroup logs:DeleteLogGroup logs:PutRetentionPolicy logs:TagResource
  # ACM (ingress cert lookup)
  acm:ListCertificates acm:DescribeCertificate
)

ARN=$(aws sts get-caller-identity --query Arn --output text)
# SSO / assumed role session ARN -> underlying IAM role ARN (keeps the /aws-reserved/... path)
if [[ $ARN == *":assumed-role/"* ]]; then
  ROLE=$(cut -d/ -f2 <<<"$ARN")
  ARN=$(aws iam get-role --role-name "$ROLE" --query Role.Arn --output text)
fi

MISSING=$(aws iam simulate-principal-policy --policy-source-arn "$ARN" \
  --action-names "${ACTIONS[@]}" \
  --query "EvaluationResults[?EvalDecision!='allowed'].[EvalActionName,EvalDecision]" \
  --output text)

if [[ -z $MISSING ]]; then
  echo "True: continue"
else
  echo "False: you need these permissions ($ARN):"
  while IFS= read -r line; do echo "  $line"; done <<<"$MISSING"
  exit 1
fi
