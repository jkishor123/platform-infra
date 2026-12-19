# org/scp-catalog

Catalog of deny-only SCP documents (ADR 0006). The default FullAWSAccess stays attached; these only take away. Rolled out in stages per policy.

<!-- BEGIN_TF_DOCS -->
### Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.9 |

### Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| allowed\_regions | Regions workloads may use. Global services are exempt via NotAction. | `list(string)` | ```[ "eu-central-1", "eu-west-3" ]``` | no |
| break\_glass\_principal\_arns | ARN patterns (ArnLike) exempt from most denies: break-glass SSO role and the bootstrap role. | `list(string)` | ```[ "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*", "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_BreakGlass_*", "arn:aws:iam::*:role/OrganizationAccountAccessRole" ]``` | no |
| ci\_apply\_principal\_arns | Pipeline apply roles; exempt ONLY from the account-protection deny (they configure it), never from the CI-identity protection. | `list(string)` | ```[ "arn:aws:iam::*:role/tf-apply" ]``` | no |
| global\_service\_actions | Actions of global services exempt from the region restriction. Review against the current AWS list when changing. | `list(string)` | ```[ "iam:*", "organizations:*", "sts:*", "sso:*", "sso-directory:*", "identitystore:*", "account:*", "route53:*", "route53domains:*", "cloudfront:*", "waf:*", "wafv2:*", "globalaccelerator:*", "shield:*", "budgets:*", "ce:*", "cur:*", "billing:*", "payments:*", "tax:*", "freetier:*", "pricing:*", "support:*", "supportplans:*", "trustedadvisor:*", "health:*", "artifact:*", "networkmanager:*", "aws-portal:*", "consolidatedbilling:*", "invoicing:*", "notifications:*", "aws-marketplace:*", "ram:*", "cloudfront-keyvaluestore:*", "s3:GetBucketLocation", "s3:ListAllMyBuckets", "s3:GetAccountPublicAccessBlock", "s3:PutAccountPublicAccessBlock", "ec2:DescribeRegions" ]``` | no |
| nonprod\_allowed\_instance\_types | EC2 instance type patterns allowed in non-prod (StringNotLike deny). | `list(string)` | ```[ "t3.*", "t4g.*", "m6i.large", "m6i.xlarge", "c6i.large", "c6i.xlarge", "r6i.large" ]``` | no |
| region\_exempt\_principal\_arns | Exact principals allowed to act outside allowed\_regions in addition to break-glass. Used for the security-account pipeline role that maintains the us-east-1 alert rules (IAM/Organizations/sign-in events exist only there). Keep it to specific role ARNs in specific accounts. | `list(string)` | `[]` | no |

### Outputs

| Name | Description |
| ---- | ----------- |
| policies | name -> { description, content (JSON), scope } ; scope says where the policy finally attaches. |
<!-- END_TF_DOCS -->
