# A library of guardrail statements, grouped so callers can compose a handful of
# them into one SCP document. Organizations allows only five SCPs per target and
# 5,120 characters per document, so the unit of reuse here is the statement, not
# the policy.
#
# Sids are kept short on purpose: every character counts against the limit.

locals {
  # Actions that would let an account escape or blind the organization's controls.
  statement_protect_organization = {
    Sid    = "ProtectOrg"
    Effect = "Deny"
    Action = [
      "organizations:LeaveOrganization",
      "organizations:DeleteOrganization",
      "organizations:RemoveAccountFromOrganization",
    ]
    Resource = "*"
  }

  statement_protect_cloudtrail = {
    Sid    = "ProtectCloudTrail"
    Effect = "Deny"
    Action = [
      "cloudtrail:StopLogging",
      "cloudtrail:DeleteTrail",
      "cloudtrail:UpdateTrail",
      "cloudtrail:PutEventSelectors",
    ]
    Resource = "*"
  }

  statement_protect_guardduty = {
    Sid    = "ProtectGuardDuty"
    Effect = "Deny"
    Action = [
      "guardduty:DeleteDetector",
      "guardduty:DisassociateFromMasterAccount",
      "guardduty:UpdateDetector",
      "guardduty:DeleteMembers",
    ]
    Resource = "*"
  }

  statement_protect_config = {
    Sid    = "ProtectConfig"
    Effect = "Deny"
    Action = [
      "config:DeleteConfigurationRecorder",
      "config:StopConfigurationRecorder",
      "config:DeleteDeliveryChannel",
      "config:DeleteConfigRule",
    ]
    Resource = "*"
  }

  statement_protect_securityhub = {
    Sid    = "ProtectSecurityHub"
    Effect = "Deny"
    Action = [
      "securityhub:DisableSecurityHub",
      "securityhub:DeleteMembers",
      "securityhub:DisassociateFromMasterAccount",
    ]
    Resource = "*"
  }

  # Global services: their API calls go to us-east-1 whatever region the caller
  # works in, so a region lock that denied them would break IAM, billing,
  # CloudFront and Route 53 everywhere.
  global_actions = [
    "account:*",
    "aws-portal:*",
    "budgets:*",
    "ce:*",
    "cloudfront:*",
    "cur:*",
    "ec2:DescribeRegions",
    "globalaccelerator:*",
    "health:*",
    "iam:*",
    "organizations:*",
    "pricing:*",
    "route53:*",
    "route53domains:*",
    "s3:GetAccountPublic*",
    "s3:ListAllMyBuckets",
    "s3:PutAccountPublic*",
    "shield:*",
    "sts:*",
    "support:*",
    "trustedadvisor:*",
    "waf:*",
    "wafv2:*",
  ]

  # Only added when there are exempt principals: an empty condition list is not
  # a valid policy.
  region_exempt_condition = length(var.region_lock_exempt_principals) == 0 ? {} : {
    ArnNotLike = { "aws:PrincipalArn" = var.region_lock_exempt_principals }
  }

  # Two statements per region list. The first denies everything outside the
  # list except global services and ACM. The second allows ACM in us-east-1 as
  # well, because CloudFront only accepts certificates from that region; every
  # other ACM use stays inside the list.
  region_statements = {
    for name, regions in {
      standard = var.allowed_regions
      gpu      = var.gpu_allowed_regions
      } : name => [
      {
        Sid       = name == "standard" ? "RegionLock" : "RegionLockGpu"
        Effect    = "Deny"
        Resource  = "*"
        NotAction = concat(local.global_actions, ["acm:*"])
        Condition = merge(
          { StringNotEquals = { "aws:RequestedRegion" = regions } },
          # ACM uses KMS on the caller's behalf to protect a certificate's private
          # key, so a CloudFront certificate in us-east-1 needs KMS there too. Only
          # calls made through ACM are exempt: for any other request this key is
          # absent, the condition holds, and the lock applies as before.
          { StringNotLike = { "kms:ViaService" = "acm.*.amazonaws.com" } },
          local.region_exempt_condition,
        )
      },
      {
        Sid      = name == "standard" ? "AcmRegionLock" : "AcmRegionLockGpu"
        Effect   = "Deny"
        Resource = "*"
        Action   = "acm:*"
        Condition = merge(
          { StringNotEquals = { "aws:RequestedRegion" = distinct(concat(regions, ["us-east-1"])) } },
          local.region_exempt_condition,
        )
      },
    ]
  }

  # The account root user should never be used for day to day work. Identity
  # Center roles are the intended path in.
  statement_deny_root_user = {
    Sid      = "DenyRoot"
    Effect   = "Deny"
    Action   = "*"
    Resource = "*"
    Condition = {
      StringLike = {
        "aws:PrincipalArn" = "arn:aws:iam::*:root"
      }
    }
  }

  # Roles created by the landing zone pipeline must not be editable from inside
  # the member account, or the guardrails become advisory.
  statement_protect_platform_roles = {
    Sid    = "ProtectPlatformRoles"
    Effect = "Deny"
    Action = [
      "iam:AttachRolePolicy",
      "iam:DeleteRole",
      "iam:DeleteRolePermissionsBoundary",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePermissionsBoundary",
      "iam:PutRolePolicy",
      "iam:UpdateAssumeRolePolicy",
      "iam:UpdateRole",
    ]
    Resource = var.protected_role_arns
    Condition = {
      ArnNotLike = {
        "aws:PrincipalArn" = var.platform_admin_principals
      }
    }
  }

  # One Identity Center for the organization, in the management account. A member
  # account creating its own instance would be a second, unmanaged way in.
  statement_deny_identity_center_instances = {
    Sid      = "DenyIdcInstances"
    Effect   = "Deny"
    Action   = "sso:CreateInstance"
    Resource = "*"
  }

  # EC2 instances must use IMDSv2, which closes off the SSRF path to instance
  # credentials that IMDSv1 leaves open.
  statement_require_imdsv2 = {
    Sid      = "RequireIMDSv2"
    Effect   = "Deny"
    Action   = "ec2:RunInstances"
    Resource = "arn:aws:ec2:*:*:instance/*"
    Condition = {
      StringNotEquals = {
        "ec2:MetadataHttpTokens" = "required"
      }
    }
  }

  # Block the public-access escape hatches that most data exposures start with.
  statement_deny_public_s3 = {
    Sid    = "DenyS3PublicAccessChanges"
    Effect = "Deny"
    Action = [
      "s3:PutAccountPublicAccessBlock",
      "s3:DeleteAccountPublicAccessBlock",
    ]
    Resource = "*"
    Condition = {
      ArnNotLike = {
        "aws:PrincipalArn" = var.platform_admin_principals
      }
    }
  }

  # An account on its way out can do nothing until it is closed or moved back.
  statement_deny_all = {
    Sid      = "DenyAll"
    Effect   = "Deny"
    Action   = "*"
    Resource = "*"
  }

  # Sandbox accounts are for experimenting, not for running expensive hardware.
  statement_restrict_instance_types = {
    Sid      = "RestrictInstanceTypes"
    Effect   = "Deny"
    Action   = "ec2:RunInstances"
    Resource = "arn:aws:ec2:*:*:instance/*"
    Condition = {
      "ForAnyValue:StringNotLike" = {
        "ec2:InstanceType" = var.sandbox_allowed_instance_types
      }
    }
  }
}
