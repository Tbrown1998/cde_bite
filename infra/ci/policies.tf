# What each CI role may do. boundary.tf is the ceiling.

# ---- plan: read-only (plans run with -lock=false) ----

data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }

  statement {
    sid       = "ReadEveryStackState"
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/*/terraform.tfstate"]
  }

  statement {
    sid       = "DecryptState"
    actions   = ["kms:Decrypt"]
    resources = [local.state_key_arn]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "read-terraform-state"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_state.json
}

# ---- apply ----

data "aws_iam_policy_document" "apply_state" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }

  statement {
    sid       = "ReadWriteAppliedStacksState"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = [for stack in var.apply_stacks : "${local.bucket_arn}/${stack}/terraform.tfstate"]
  }

  statement {
    sid       = "LockAppliedStacks"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for stack in var.apply_stacks : "${local.bucket_arn}/${stack}/terraform.tfstate.tflock"]
  }

  statement {
    sid       = "UseStateKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [local.state_key_arn]
  }
}

resource "aws_iam_role_policy" "apply_state" {
  name   = "write-terraform-state"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_state.json
}

# Account guardrails: create and update only.
data "aws_iam_policy_document" "apply_account" {
  # Account-level settings have no ARN, so "*".
  statement {
    sid = "AccountGuardrails"
    actions = [
      "s3:PutAccountPublicAccessBlock",
      "ec2:EnableEbsEncryptionByDefault",
      "ce:UpdateCostAllocationTagsStatus",
    ]
    resources = ["*"]
  }

  statement {
    sid = "AccessAnalyzer"
    actions = [
      "access-analyzer:CreateAnalyzer",
      "access-analyzer:TagResource",
      "access-analyzer:UntagResource",
    ]
    resources = ["arn:aws:access-analyzer:${var.region}:${local.account_id}:analyzer/cdebite-account"]
  }

  statement {
    sid       = "AccessAnalyzerServiceRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/aws-service-role/access-analyzer.amazonaws.com/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["access-analyzer.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "apply_account" {
  name   = "stack-account"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_account.json
}

# Network: CI can build it and switch the NAT gateway on/off, but can't delete the VPC,
# subnets, IGW, Elastic IP or the VPC flow log. Those are laptop-only.
locals {
  ec2_arn = "arn:aws:ec2:${var.region}:*:*"

  network_create_actions = [
    "ec2:CreateVpc",
    "ec2:CreateSubnet",
    "ec2:CreateInternetGateway",
    "ec2:CreateRouteTable",
    "ec2:AllocateAddress",
    "ec2:CreateNatGateway",
    "ec2:CreateVpcEndpoint",
    "ec2:CreateSecurityGroup",
    "ec2:AuthorizeSecurityGroupIngress",
    "ec2:AuthorizeSecurityGroupEgress",
    "ec2:CreateFlowLogs",
  ]
}

data "aws_iam_policy_document" "apply_network" {
  # EC2 create calls have no ARN yet, so limited by action and region.
  statement {
    sid = "BuildNetwork"
    actions = concat(local.network_create_actions, [
      "ec2:AttachInternetGateway",
      "ec2:AssociateRouteTable",
      "ec2:CreateRoute",
      "ec2:AssociateNatGatewayAddress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules",
      "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
      "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
    ])
    resources = [local.ec2_arn]
  }

  statement {
    sid       = "TagOnCreate"
    actions   = ["ec2:CreateTags"]
    resources = [local.ec2_arn]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = [for a in local.network_create_actions : trimprefix(a, "ec2:")]
    }
  }

  # Change/delete only resources tagged with my Project (lets CI remove the NAT gateway).
  statement {
    sid = "ChangeOwnNetwork"
    actions = [
      "ec2:CreateTags",
      "ec2:DeleteTags",
      "ec2:ModifyVpcAttribute",
      "ec2:ModifySubnetAttribute",
      "ec2:DeleteNatGateway",
      "ec2:DisassociateNatGatewayAddress",
      "ec2:DeleteRoute",
      "ec2:ReplaceRoute",
      "ec2:DeleteRouteTable",
      "ec2:DisassociateRouteTable",
      "ec2:ReplaceRouteTableAssociation",
      "ec2:ModifyVpcEndpoint",
      "ec2:DeleteVpcEndpoints",
      "ec2:DeleteSecurityGroup",
    ]
    resources = [local.ec2_arn]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["cdebite"]
    }
  }

  # Terraform adopts the default SG (untagged) to strip its rules.
  statement {
    sid       = "TagDefaultSecurityGroup"
    actions   = ["ec2:CreateTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:security-group/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid       = "RemoveNatFlowLog"
    actions   = ["ec2:DeleteFlowLogs"]
    resources = [local.ec2_arn]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Name"
      values   = ["cdebite-nat-flow-log"]
    }
  }

  # The first regional NAT gateway creates its service-linked role.
  statement {
    sid       = "NatGatewayServiceRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/aws-service-role/ec2-nat-gateway.amazonaws.com/AWSServiceRoleForNATGateway"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["ec2-nat-gateway.amazonaws.com"]
    }
  }

  # Log delivery calls have no ARN.
  statement {
    sid       = "FlowLogDelivery"
    actions   = ["logs:CreateLogDelivery", "logs:DeleteLogDelivery"]
    resources = ["*"]
  }

  statement {
    sid       = "EndpointPrivateDns"
    actions   = ["route53:AssociateVPCWithHostedZone"]
    resources = ["arn:aws:route53:::hostedzone/*"]
  }

  statement {
    sid = "FlowLogBucket"
    actions = [
      "s3:CreateBucket",
      "s3:PutBucketTagging",
      "s3:TagResource",
      "s3:UntagResource",
      "s3:PutBucketPolicy",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketOwnershipControls",
      "s3:PutEncryptionConfiguration",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
    ]
    resources = ["arn:aws:s3:::cdebite-flow-logs-*"]
  }
}

resource "aws_iam_role_policy" "apply_network" {
  name   = "stack-network"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_network.json
}

# Storage: CI can build and change, never delete (key, buckets, ECR, volume).
locals {
  kms_key_arn = "arn:aws:kms:${var.region}:${local.account_id}:key/*"
}

data "aws_iam_policy_document" "apply_storage" {
  # A new key has no ARN yet, so limited by its required tags.
  statement {
    sid       = "CreateDataKey"
    actions   = ["kms:CreateKey", "kms:TagResource"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid = "ManageOwnKeys"
    actions = [
      "kms:PutKeyPolicy",
      "kms:EnableKeyRotation",
      "kms:UpdateKeyDescription",
      "kms:TagResource",
      "kms:UntagResource",
    ]
    resources = [local.kms_key_arn]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["cdebite"]
    }
  }

  # Skipping the lockout check could lock everyone out of the key.
  statement {
    sid       = "NoLockoutBypass"
    effect    = "Deny"
    actions   = ["kms:CreateKey", "kms:PutKeyPolicy"]
    resources = ["*"]

    condition {
      test     = "Bool"
      variable = "kms:BypassPolicyLockoutSafetyCheck"
      values   = ["true"]
    }
  }

  statement {
    sid     = "DataKeyAlias"
    actions = ["kms:CreateAlias", "kms:UpdateAlias"]
    resources = [
      "arn:aws:kms:${var.region}:${local.account_id}:alias/cdebite-data",
      local.kms_key_arn,
    ]
  }

  statement {
    sid = "EncryptVolumesWithDataKey"
    actions = [
      "kms:DescribeKey",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:Decrypt",
      "kms:ReEncryptFrom",
      "kms:ReEncryptTo",
    ]
    resources = [local.kms_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ec2.${var.region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid       = "VolumeGrants"
    actions   = ["kms:CreateGrant"]
    resources = [local.kms_key_arn]

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid = "DataBuckets"
    actions = [
      "s3:CreateBucket",
      "s3:PutBucketTagging",
      "s3:TagResource",
      "s3:UntagResource",
      "s3:PutBucketPolicy",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketOwnershipControls",
      "s3:PutEncryptionConfiguration",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
    ]
    resources = [
      "arn:aws:s3:::cdebite-landing-*",
      "arn:aws:s3:::cdebite-ops-*",
    ]
  }

  statement {
    sid = "ImageRepository"
    actions = [
      "ecr:CreateRepository",
      "ecr:PutLifecyclePolicy",
      "ecr:PutImageScanningConfiguration",
      "ecr:PutImageTagMutability",
      "ecr:TagResource",
      "ecr:UntagResource",
    ]
    resources = ["arn:aws:ecr:${var.region}:${local.account_id}:repository/${var.ecr_repository_name}"]
  }

  statement {
    sid       = "CreateDataVolumes"
    actions   = ["ec2:CreateVolume"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:volume/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid       = "TagVolumesOnCreate"
    actions   = ["ec2:CreateTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:volume/*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateVolume"]
    }
  }

  statement {
    sid       = "ChangeOwnVolumes"
    actions   = ["ec2:ModifyVolume", "ec2:CreateTags", "ec2:DeleteTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:volume/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["cdebite"]
    }
  }
}

resource "aws_iam_role_policy" "apply_storage" {
  name   = "stack-storage"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_storage.json
}

# IAM: only roles under the workload path, only with the workload boundary, never assumable by CI.
locals {
  workload_roles    = "arn:aws:iam::${local.account_id}:role${var.workload_role_path}*"
  workload_profiles = "arn:aws:iam::${local.account_id}:instance-profile${var.workload_role_path}*"
}

data "aws_iam_policy_document" "apply_iam" {
  statement {
    sid = "BoundedWorkloadRoles"
    actions = [
      "iam:CreateRole",
      "iam:PutRolePermissionsBoundary",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
    ]
    resources = [local.workload_roles]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.workload_boundary.arn]
    }
  }

  statement {
    sid = "ChangeWorkloadRoles"
    actions = [
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:DeleteRole",
    ]
    resources = [local.workload_roles]
  }

  statement {
    sid = "InstanceProfiles"
    actions = [
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:UntagInstanceProfile",
    ]
    resources = [local.workload_profiles]
  }

  # Adding a role to an instance profile counts as passing it.
  statement {
    sid       = "PassWorkloadRolesToEc2"
    actions   = ["iam:PassRole"]
    resources = [local.workload_roles]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "apply_iam" {
  name   = "stack-iam"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_iam.json
}

# Host: CI manages the launch template and ASG. Instance refreshes are started from my laptop.
locals {
  host_group_arn = "arn:aws:autoscaling:${var.region}:${local.account_id}:autoScalingGroup:*:autoScalingGroupName/${var.host_group_name}"
}

data "aws_iam_policy_document" "apply_host" {
  # checkov:skip=CKV_AWS_356:RunInstances is only ever a dry run here (Auto Scaling checks I could launch the template); it is limited to Frankfurt

  statement {
    sid       = "CreateLaunchTemplates"
    actions   = ["ec2:CreateLaunchTemplate"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:launch-template/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid = "ChangeOwnLaunchTemplates"
    actions = [
      "ec2:CreateLaunchTemplateVersion",
      "ec2:ModifyLaunchTemplate",
      "ec2:DeleteLaunchTemplate",
      "ec2:DeleteLaunchTemplateVersions",
      "ec2:CreateTags",
      "ec2:DeleteTags",
    ]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:launch-template/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["cdebite"]
    }
  }

  statement {
    sid       = "TagOnCreate"
    actions   = ["ec2:CreateTags"]
    resources = [local.ec2_arn]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateLaunchTemplate", "RunInstances"]
    }
  }

  statement {
    sid       = "ReadAmiParameter"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:${var.region}::parameter/aws/service/ami-amazon-linux-latest/*"]
  }

  # Auto Scaling dry-runs RunInstances as the caller; real launches use its service-linked role.
  statement {
    sid     = "LaunchCheck"
    actions = ["ec2:RunInstances"]
    resources = [
      "arn:aws:ec2:${var.region}:${local.account_id}:*",
      "arn:aws:ec2:${var.region}::image/*",
      "arn:aws:ec2:${var.region}::snapshot/*",
    ]
  }

  statement {
    sid = "HostGroup"
    actions = [
      "autoscaling:CreateAutoScalingGroup",
      "autoscaling:UpdateAutoScalingGroup",
      "autoscaling:DeleteAutoScalingGroup",
      "autoscaling:CreateOrUpdateTags",
      "autoscaling:DeleteTags",
    ]
    resources = [local.host_group_arn]
  }

  statement {
    sid       = "AutoScalingServiceRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/aws-service-role/autoscaling.amazonaws.com/AWSServiceRoleForAutoScaling"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["autoscaling.amazonaws.com"]
    }
  }
}

# Managed policy: inline policies on one role are capped at 10,240 chars in total.
resource "aws_iam_policy" "apply_host" {
  name        = "cdebite-ci-stack-host"
  description = "What CI needs to apply infra/host: the Airflow host's launch template and Auto Scaling group"
  policy      = data.aws_iam_policy_document.apply_host.json
}

resource "aws_iam_role_policy_attachment" "apply_host" {
  role       = aws_iam_role.apply.name
  policy_arn = aws_iam_policy.apply_host.arn
}

# Budget and its alert topic. Managed policy for the same size cap.
data "aws_iam_policy_document" "apply_account_cost" {
  statement {
    sid = "MonthlyBudget"
    actions = [
      "budgets:ModifyBudget",
      "budgets:ViewBudget",
      "budgets:TagResource",
      "budgets:UntagResource",
      "budgets:ListTagsForResource",
    ]
    resources = ["arn:aws:budgets::${local.account_id}:budget/cdebite-monthly"]
  }

  statement {
    sid = "BudgetAlertsTopic"
    actions = [
      "sns:CreateTopic",
      "sns:GetTopicAttributes",
      "sns:SetTopicAttributes",
      "sns:TagResource",
      "sns:UntagResource",
      "sns:ListTagsForResource",
    ]
    resources = ["arn:aws:sns:${var.region}:${local.account_id}:cdebite-budget-alerts"]
  }
}

resource "aws_iam_policy" "apply_account_cost" {
  name        = "cdebite-ci-stack-account-cost"
  description = "What CI needs to apply the cost guardrail in infra/account: the monthly budget and its alert topic"
  policy      = data.aws_iam_policy_document.apply_account_cost.json
}

resource "aws_iam_role_policy_attachment" "apply_account_cost" {
  role       = aws_iam_role.apply.name
  policy_arn = aws_iam_policy.apply_account_cost.arn
}

# ---- image: push to ECR ----

data "aws_iam_policy_document" "image_push" {
  # The registry login token only accepts "*".
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushOneRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = ["arn:aws:ecr:${var.region}:${local.account_id}:repository/${var.ecr_repository_name}"]
  }
}

resource "aws_iam_role_policy" "image_push" {
  name   = "push-airflow-image"
  role   = aws_iam_role.image.id
  policy = data.aws_iam_policy_document.image_push.json
}
