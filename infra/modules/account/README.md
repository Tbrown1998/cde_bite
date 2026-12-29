# infra/modules/account

**In one sentence:** Account-wide guardrails that cost nothing: no public buckets anywhere, every disk encrypted, a scanner for anything shared outside the account, cost tags, and a 15 USD monthly budget that emails me.

<p align="center"><img src="../../../docs/diagrams/png/cost_guardrails.png" alt="What costs money, when, and what stops it running away" width="100%"></p>

How to read it:

- Orange box: what only costs money while the runtime switch is on.
- Grey box: what is always on, about 5.75 USD a month.
- Dashed lines: what the budget watches and which tags split the bill.

## Files

| File | What's in it |
|---|---|
| `main.tf` | All seven resource blocks |
| `variables.tf`, `outputs.tf`, `versions.tf` | Two inputs, two outputs, provider versions |

## Everything in state

9 resources. In state each address starts with `module.account.`

| Address | Name | What it does |
|---|---|---|
| `aws_s3_account_public_access_block.this` | | No bucket in this account can be made public, whatever its own settings say |
| `aws_ebs_encryption_by_default.this` | | Every new disk and snapshot in Frankfurt is encrypted, even if a resource forgets to ask |
| `aws_accessanalyzer_analyzer.account` | `cdebite-account` | Flags any bucket, key or role shared outside the account |
| `aws_ce_cost_allocation_tag.this["Project"]`, `["Environment"]`, `["Component"]` | Three tags | Turns those tags into columns in Cost Explorer |
| `aws_budgets_budget.monthly` | `cdebite-monthly` | Watches the whole account against 15 USD a month |
| `aws_sns_topic.budget_alerts` | `cdebite-budget-alerts` | Where the budget sends its alerts |
| `aws_sns_topic_policy.budget_alerts` | | Lets AWS Budgets publish to the topic, and only for budgets in my account |

## How it works

- These settings belong to the account, not to one bucket or server. They still protect something I make by hand and forget about.
- The budget has three alerts: 50 % and 80 % of the limit actually spent, and 100 % forecast. The forecast one matters most, because it warns before the money is gone.
- A budget only tells me. It doesn't stop anything. What stops spending is the runtime switch.
- AWS updates billing data a few times a day, so an alert can come hours after the spending.
- A cost tag counts from the day it's switched on. Cost Explorer doesn't split earlier spending by it unless I ask AWS to backfill.
- The topic isn't encrypted with a key. AWS Budgets can't publish to a topic encrypted with the AWS managed key, and the message only holds spending figures.

CI applies this module after my approval. Its role can't switch disk encryption off, or delete the analyzer or the topic.

## Subscribing my email

My email address isn't in this public repo or in state. I subscribe it once, and AWS sends a link to confirm:

```bash
aws sns subscribe --region eu-central-1 --protocol email --notification-endpoint <my email> \
  --topic-arn "$(aws sns list-topics --region eu-central-1 --query 'Topics[?ends_with(TopicArn, `:cdebite-budget-alerts`)].TopicArn' --output text)"
```

`aws sns list-subscriptions-by-topic --topic-arn <topic ARN>` shows whether the subscription is confirmed.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `monthly_budget_usd` | `15` | The limit the percentages are measured against |
| `cost_allocation_tags` | `Project`, `Environment`, `Component` | Which tags become billing columns |

| Output | Used for |
|---|---|
| `budget_alerts_topic_arn` | The topic my email subscribes to |
| `access_analyzer_arn` | Reference |

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Watches | The whole AWS account | Spend, public access, external sharing |
| Uses | The tags every stack sets through `default_tags` | Cost per project, environment and component |
| Applied by | [.github/workflows/terraform.yml](../../../.github/workflows/README.md) | As part of `infra/aws` |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| No budget emails ever | Subscription never confirmed | `aws sns list-subscriptions-by-topic --topic-arn <topic ARN>` | Subscribe again and click the link |
| Budget email arrives | Spend is climbing | Cost Explorer, grouped by `Component` | Usually the runtime was left on: set `runtime_enabled` to false in a PR |
| Access Analyzer finding | Something is shared outside the account | IAM Access Analyzer in the console lists each finding | Expected ones: GitHub OIDC and Snowflake. Anything else, remove the sharing |
| A bucket refuses a public policy | On purpose | | Nothing in this project should be public |
