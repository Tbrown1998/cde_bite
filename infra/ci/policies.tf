# What each CI role may do. The ceiling for all of them is boundary.tf.

# ---- plan: read every stack's state, write nothing ----
# CI plans run with -lock=false, so the plan role never writes a lock file.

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

# ---- apply: read and write state for the stacks CI applies, plus each stack's own actions ----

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

  # S3 native locking: create the .tflock object, read it, delete it when done.
  statement {
    sid       = "LockAppliedStacks"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for stack in var.apply_stacks : "${local.bucket_arn}/${stack}/terraform.tfstate.tflock"]
  }

  # Decrypt to read, GenerateDataKey to write. The bucket's default encryption does the rest.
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

# infra/modules/account: account-wide guardrails. Create and update only; CI can't remove them.
data "aws_iam_policy_document" "apply_account" {
  # Account-level settings have no resource ARN, so AWS only accepts "*" here.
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

  # Access Analyzer creates its service-linked role the first time.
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

# infra/modules/network: the VPC, subnets, routes, NAT gateway, endpoints, security groups
# and flow logs. CI can build all of it and switch the NAT gateway on and off, but
# can't remove the parts that must outlive the switch: it has no permission to
# delete the VPC, subnets or internet gateway, release the Elastic IP, delete the
# VPC flow log or delete the flow log bucket. Those stay laptop-only.
locals {
  ec2_arn = "arn:aws:ec2:${var.region}:*:*"

  # Create actions that tag the new resource in the same call (default_tags).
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
  # Building. EC2 create calls have no ARN until the resource exists, so these
  # are limited by action and region rather than by resource.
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

  # Tags written by the create call itself.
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

  # Changing and removing: only resources that already carry my Project tag.
  # This is what lets CI switch the NAT gateway off (delete the NAT gateway and
  # its route) without touching anything else in the account.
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

  # A new VPC's default security group comes untagged. Terraform adopts it to
  # remove its rules and tag it, so CI may tag security groups.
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

  # The NAT gateway's flow log is removed with the NAT gateway. The VPC flow log
  # has a different Name tag, so CI can't remove it.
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

  # The first regional NAT gateway in an account makes AWS create its service-linked
  # role (AWSServiceRoleForNATGateway), which lets VPC attach my Elastic IP to it.
  # Only that one role, for that one service.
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

  # Flow logs delivered to S3 use a log delivery behind the scenes. These calls
  # have no resource ARN, so AWS only accepts "*".
  statement {
    sid       = "FlowLogDelivery"
    actions   = ["logs:CreateLogDelivery", "logs:DeleteLogDelivery"]
    resources = ["*"]
  }

  # Interface endpoints with private DNS attach an AWS-managed private hosted zone to my VPC.
  statement {
    sid       = "EndpointPrivateDns"
    actions   = ["route53:AssociateVPCWithHostedZone"]
    resources = ["arn:aws:route53:::hostedzone/*"]
  }

  # The flow log bucket, by name prefix. Settings only: no delete actions.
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

# infra/modules/storage: the data key, the landing and ops buckets, the ECR repository and
# the Airflow host's data volume. CI can build and change all of it, but can't delete any
# of it: no key deletion, no bucket or repository deletion, no volume deletion.
# Those stay laptop-only, and the key and buckets also refuse them in their own policies.
locals {
  kms_key_arn = "arn:aws:kms:${var.region}:${local.account_id}:key/*"
}

data "aws_iam_policy_document" "apply_storage" {
  # A new key has no ARN yet, so CreateKey (and tagging it in the same call) is
  # limited by the tags it must carry.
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

  # A key policy that skips the lockout check could lock everyone out of the key.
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

  # An alias needs permission on both the alias and the key it points to.
  statement {
    sid     = "DataKeyAlias"
    actions = ["kms:CreateAlias", "kms:UpdateAlias"]
    resources = [
      "arn:aws:kms:${var.region}:${local.account_id}:alias/cdebite-data",
      local.kms_key_arn,
    ]
  }

  # Creating an encrypted EBS volume: EC2 uses my key on my behalf through a grant.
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

  # Buckets by name prefix. Settings only: no delete actions.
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

  # A new volume has no ID yet: limited by Region and by the tags it must carry.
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

# infra/modules/iam: the roles my workloads use (Airflow host, Snowflake's landing role)
# and the host's instance profile. CI may only touch roles under the
# workload path, may only create them with the workload boundary attached, and (by
# the CI boundary) can never assume them.
locals {
  workload_roles    = "arn:aws:iam::${local.account_id}:role${var.workload_role_path}*"
  workload_profiles = "arn:aws:iam::${local.account_id}:instance-profile${var.workload_role_path}*"
}

data "aws_iam_policy_document" "apply_iam" {
  # Creating a role and writing its policies only works with my workload boundary on it.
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

  # Putting a role into an instance profile counts as passing it to EC2.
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

# infra/modules/host: the Airflow host's launch template and its Auto Scaling group of one. CI can
# create, change and remove both (the host is disposable: its data lives on the volume from
# infra/modules/storage), switch the group between zero and one instance and point it at a new
# release. Every launch template must carry my Project tag, and the group is named.
# Replacing a running instance (an instance refresh) is mine to start, from my laptop.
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

  # Tags written by the create call itself: the launch template's own tags, and the tags a
  # launch puts on the instance, its root volume and its network interface.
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

  # The template names its AMI as a public SSM parameter; EC2 checks that I can read it.
  statement {
    sid       = "ReadAmiParameter"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:${var.region}::parameter/aws/service/ami-amazon-linux-latest/*"]
  }

  # Auto Scaling dry-runs RunInstances with the caller's credentials when a group is created
  # or updated, to prove the caller could launch the template itself. The real
  # launches run as Auto Scaling's service-linked role.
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

  # The first Auto Scaling group in an account makes AWS create its service-linked role
  # (AWSServiceRoleForAutoScaling), which launches the instances. Only that one role.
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

# A managed policy, not an inline one like the stacks above: AWS caps all inline policies on
# one role at 10,240 characters together, and the apply role's are already close to it.
# CI can't edit this policy (no iam:CreatePolicyVersion, and the CI boundary protects it).
resource "aws_iam_policy" "apply_host" {
  name        = "cdebite-ci-stack-host"
  description = "What CI needs to apply infra/host: the Airflow host's launch template and Auto Scaling group"
  policy      = data.aws_iam_policy_document.apply_host.json
}

resource "aws_iam_role_policy_attachment" "apply_host" {
  role       = aws_iam_role.apply.name
  policy_arn = aws_iam_policy.apply_host.arn
}

# infra/modules/account, cost guardrail: the monthly budget and the topic its alerts go to.
# Managed, like stack-host, to keep the apply role's inline policies under AWS's cap.
# Budgets has no delete permission of its own (ModifyBudget covers it), so CI could remove
# the budget through Terraform; the topic itself it can't delete.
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

# ---- image: push the Airflow image to one ECR repository ----

data "aws_iam_policy_document" "image_push" {
  # The registry login token is account-wide; AWS only accepts "*" for it.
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
