# aws-landing-zone

A multi-account AWS landing zone built from AWS Organizations primitives with Terraform: an organizational unit tree, service control policies composed from a shared statement library, IAM Identity Center permission sets, and delegated administration for the security services. Deployed from GitHub Actions using OIDC federation, with no long-lived AWS keys anywhere.

[![Terraform](https://github.com/vlad-radu-anca/aws-landing-zone/actions/workflows/terraform.yaml/badge.svg)](https://github.com/vlad-radu-anca/aws-landing-zone/actions/workflows/terraform.yaml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

## Why not Control Tower

Control Tower is usually the right answer in a real enterprise, and [ADR 0001](docs/decisions/0001-organizations-over-control-tower.md) records that tradeoff in full. The short version: Control Tower is a managed service that owns the resources it creates, so they never enter your state, it consumes some of the five SCP attachment slots on the OUs it governs, and it turns on Config recorders everywhere, which is the line item that surprises people. Building on Organizations directly keeps everything in code and costs nothing to run.

## Layout

```
bootstrap/          S3 state bucket. Run once with local state.
policies/           Library of SCP statements, composed into documents by the caller.
modules/
  organization/     Organization, OU tree, delegated administrators.
  scp/              Renders and attaches a policy, with a size guard.
  identity-center/  Permission sets, groups, account assignments.
  security-baseline/ Delegated admins, organization trail, Access Analyzer.
live/
  organization/     The root configuration applied to the management account.
```

`live/` holds state and provider configuration. `modules/` and `policies/` hold none, so they stay reusable.

## Organizational units

```
Root
├── Security          GuardDuty, Security Hub and Access Analyzer delegated admin
├── Infrastructure    Shared networking and platform services
├── Workloads
│   ├── Prod
│   ├── NonProd
│   └── Gpu           Accounts that need GPU instances, the one place us-west-2 is allowed
├── Sandbox           Cheap, region locked, instance types capped
└── Suspended         Accounts on their way out, denied everything
```

The tree is deliberately shallow. Organizations allows five levels of nesting, but SCPs intersect as you descend, so a deep tree makes the effective permissions at a leaf hard to reason about.

## Guardrails

Service control policies are composed from statements in [`policies/`](policies/statements.tf) rather than written per policy, because **each target can carry only five attached SCPs, and each document is capped at 5,120 characters**. Those two limits bind long before the number of accounts does.

| Policy | Attached to | Statements |
| --- | --- | --- |
| `org-baseline` | Root | Deny leaving the organization, deny stopping CloudTrail, GuardDuty, Config or Security Hub |
| `identity-baseline` | Root | Deny root user activity, protect the platform roles, protect the S3 public access block, deny member accounts their own Identity Center instance |
| `workloads` | Workloads/Prod, Workloads/NonProd, Infrastructure, Security | EU region lock, require IMDSv2 |
| `workloads-gpu` | Workloads/Gpu | Region lock widened to us-west-2, require IMDSv2 |
| `sandbox` | Sandbox | EU region lock, cap instance types |
| `suspended` | Suspended | Deny everything, for accounts being retired |

**Regions.** Workloads run in eu-central-1 and eu-west-1. Two exceptions are written into the policies rather than granted ad hoc:

- **us-east-1 for global services and CloudFront certificates.** IAM, Organizations, billing, Route 53 and CloudFront send their API calls to us-east-1 whatever region you work in, so the lock exempts them. ACM is exempted in us-east-1 only, because CloudFront accepts certificates from nowhere else; every other ACM use stays in the EU. ACM also calls KMS on the caller's behalf to protect the certificate's key, so KMS calls made through ACM (`kms:ViaService`) are exempt too; any other KMS use in us-east-1 stays denied. The first real CloudFront deploy found that one.
- **us-west-2 for the Gpu OU only**, where GPU capacity was actually available when the EU regions had none. An SCP can only deny, never grant back, so the lock is attached to each OU below Workloads instead of to Workloads itself; otherwise the Gpu OU could not be wider than its parent.

[`modules/scp`](modules/scp/main.tf) fails at **plan** time if a document exceeds the limit, with a message pointing at the fix, rather than letting AWS reject it during apply. Every plan also reports the headroom left:

```
scp_document_sizes = {
  org-baseline      = { size = 954, remaining = 4166 }
  identity-baseline = { size = 1009, remaining = 4111 }
  workloads         = { size = 873, remaining = 4247 }
  workloads-gpu     = { size = 903, remaining = 4217 }
  sandbox           = { size = 914, remaining = 4206 }
  suspended         = { size = 100, remaining = 5020 }
}
```

When a document does get close to full, the fixes in order are: merge statements, replace explicit resource lists with wildcards plus a condition, and move resource-side controls into a resource control policy, which has its own separate attachment budget.

## Access

Identity Center defines five permission sets, granted to groups and never to individual users, so joining a team is the only thing that grants access.

| Permission set | Session | For |
| --- | --- | --- |
| `Administrator` | 1 hour | Platform engineers. Short on purpose, so a forgotten session stops being useful quickly. |
| `PowerUser` | 8 hours | Day to day engineering, without IAM management |
| `ReadOnly` | 8 hours | Anyone who needs to look but not touch |
| `SecurityAudit` | 8 hours | Security review across the organization |
| `Billing` | 4 hours | Cost and usage visibility |

`platform-engineers` gets `Administrator` and `ReadOnly` in every vended account, so a new account is reachable from the access portal as soon as it exists. Each assignment becomes an IAM role in the account (`AWSReservedSSO_<permission set>_*`), assumed with short-lived credentials after an MFA sign-in. Costs are read in the management account, which pays for every member: `finance` gets the `Billing` permission set there and nothing else, so Cost Explorer shows each account side by side without anyone holding administrator in the management account. Member accounts have no IAM users and no access keys: people come in through Identity Center, pipelines through OIDC roles, and `OrganizationAccountAccessRole` remains as the break-glass path from the management account.

## Accounts

One AWS account per project that runs on AWS, created from [`live/organization/accounts.tf`](live/organization/accounts.tf). Projects that only run on kind in CI need none.

| Account | OU | For |
| --- | --- | --- |
| `security` | Security | Security tooling, delegated administrator (planned) |
| `log-archive` | Security | The organization's CloudTrail and Config logs (planned) |
| `website` | Workloads/Prod | Personal site: S3, CloudFront, Lambda |
| `clinical-ai` | Workloads/Gpu | private-clinical-ai: EKS with a GPU, deployed and destroyed per run |
| `agentcore` | Workloads/NonProd | agentcore-order-agent: Bedrock AgentCore |
| `iot` | Workloads/NonProd | IoT platform (planned) |
| `data` | Workloads/NonProd | Data and MLOps platform (planned) |
| `sandbox` | Sandbox | Experiments, cheap instance types only |

Adding a project:

1. Create its root address, `aws-<name>@<domain>`, as a forwarding rule at the DNS provider. Every account needs a unique, working address.
2. Add one line to `local.accounts` with its OU, and open a pull request. The plan shows the new account.
3. Merge and approve the `landing-zone` environment.

**Account baseline.** Each account then gets the same setup from [`modules/account-baseline`](modules/account-baseline/main.tf), applied inside it by the same pipeline (one folder per account under `live/accounts/`, since Terraform cannot create providers in a loop):

- the project's own **state bucket**, versioned, encrypted and TLS-only;
- the **GitHub OIDC provider** and two roles for the project's repository, trusted by its numeric IDs: `platform-github-plan` (pull requests and main, read-only) and `platform-github-deploy` (one protected environment);
- a **budget** for the account;
- `platform-landing-zone-read`, a read-only role that lets pull requests plan the account without administrator rights. The approved apply uses `OrganizationAccountAccessRole`; a new account's first baseline is applied after approval and planned on pull requests from then on.

Every role is named `platform-*`, which the identity baseline SCP protects: not even the project's own deploy role can edit them or widen their trust. Member account IDs are masked in the logs before any step can print them.

New accounts have **no root credentials**: centralised root access management lets the management account run the few tasks that need root (such as unlocking a bucket with a broken policy) without any member keeping a root password. Accounts are long-lived, because closing one takes 90 days; removing a line fails the plan rather than closing the account. To retire one, move it to Suspended, whose policy denies everything.

## Cost guardrails

[`live/organization/billing.tf`](live/organization/billing.tf) watches spend for the whole organization from the management account, which pays for every member account:

- A monthly budget (50 USD by default) that emails at 40% and 100% of actual spend and at 100% of the forecast.
- Cost Anomaly Detection per service, emailing any anomaly with a total impact of 5 USD or more. A budget cannot catch a forgotten GPU in the first week of a month; an anomaly monitor can.

The alert address comes from a secret, so it is not in the repository.

## Deployment

Nothing in CI holds an AWS key. GitHub mints an OIDC token that AWS trusts, exchanged for a short-lived role. The roles trust this repository by its numeric owner and repository IDs (GitHub's immutable subject claim), so a renamed repository keeps access and a new repository reusing the name gets none.

- **Pull request:** `fmt`, `validate` for every directory, `tflint`, `trivy`, then `plan` with a read-only role that reads the state without taking the lock. The comment lists the resources that would change, not their attributes: a full plan carries account IDs in every ARN, and the logs and comments of a public repository are public.
- **Destroy guard:** the plan fails if it would delete or replace any organization, OU, policy, policy attachment or account. Replacing an OU moves its accounts and a detached policy leaves them unguarded, so that must never be a side effect. A deliberate removal needs the repository variable `ALLOW_ORG_DESTROY=true` for that one change, which the audit log records. The guard exists because it caught a real bug: a data source with `depends_on` made the root ID unknown whenever the organization's settings changed, and the plan wanted to replace every OU.
- **Merge to `main`:** plan again, then `apply` with the apply role. That role trusts only the `landing-zone` environment, and the environment requires a reviewer, so merging alone never changes the organization.

Role ARNs, the state bucket and the alert address are repository and environment **secrets**, not variables: none is a credential, but secrets are masked in public logs.

### First run

Everything after this runs from GitHub Actions. This part cannot, because it creates the roles the pipeline uses. It needs administrator credentials in the management account and IAM Identity Center enabled once in the console (it has no API to enable it). Enabling it with Organizations also creates the organization; Terraform adopts it with an import block.

```sh
# 1. An empty state bucket in the management account (names are global: pick your own)
aws s3api create-bucket --bucket <state-bucket> --region eu-central-1 \
  --create-bucket-configuration LocationConstraint=eu-central-1

# 2. Bootstrap: adopts the bucket (versioning, encryption, TLS-only) and creates the two GitHub roles.
#    The GitHub OIDC provider must already exist in the account; it is read, not created.
cd bootstrap
terraform init -backend-config="bucket=<state-bucket>" -backend-config="region=eu-central-1"
terraform apply -var state_bucket_name=<state-bucket>
terraform output github_setup

# 3. GitHub: secrets from that output, plus the alert address, and the protected environment
gh secret set AWS_PLAN_ROLE_ARN
gh secret set TF_STATE_BUCKET
gh secret set BILLING_ALERT_EMAIL
gh secret set ORGANIZATION_ID      # aws organizations describe-organization --query Organization.Id
gh secret set ACCOUNT_EMAIL_DOMAIN # domain of the member accounts' root addresses
gh secret set STATE_BUCKET_PREFIX  # project state buckets are <prefix>-<project>-tfstate
gh secret set AWS_APPLY_ROLE_ARN --env landing-zone   # after creating the environment with a required reviewer
```

From then on, a pull request shows the plan and a merge applies it after approval.

## Requirements

- Terraform >= 1.10, for S3 native state locking (`use_lockfile`), which removes the DynamoDB lock table older setups needed
- AWS provider ~> 6.0
- A management account with IAM Identity Center already enabled, since it cannot be turned on through the API
- The GitHub OIDC identity provider already present in the management account (one per account, shared by every repository)

## Status

Deployed from GitHub Actions since December 2026: the organization, OUs, guardrails, Identity Center and cost alerts. Account vending creates the accounts; next, each account gets its own baseline (state bucket, OIDC roles for its repository, budget) from `live/accounts/<name>`. The security baseline stays off until the Security and Log Archive accounts exist.

## License

[Apache-2.0](LICENSE)
