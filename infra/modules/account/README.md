# infra/modules/account

**In one sentence:** Account-wide guardrails that cost nothing: no public buckets anywhere, every disk encrypted, a scanner for anything shared outside the account, cost tags, and a 15 USD monthly budget that emails me.

<p align="center"><img src="../../../docs/diagrams/png/cost_guardrails.png" alt="What costs money, when, and what stops it running away" width="100%"></p>

<sub>Still picture: [PNG](../../../docs/diagrams/png/cost_guardrails.png) · Source: [cost_guardrails.mmd](../../../docs/diagrams/src/cost_guardrails.mmd) · [How to read my diagrams](../../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Orange box: what only costs money while the runtime switch is on.
- Grey box: what is always on, about 5.75 USD a month.
- Dashed lines: what the budget watches and which tags split the bill.

## What's here

| Resource | Name | What it does |
|---|---|---|
| S3 account public access block | | No bucket in this account can be made public, whatever its own settings say |
| EBS encryption by default | | Every new disk and snapshot in Frankfurt is encrypted, even if a resource forgets to ask |
| IAM Access Analyzer | `cdebite-account` | Flags any bucket, key or role shared outside the account |
| Cost allocation tags | `Project`, `Environment`, `Component` | Turns my tags into columns in Cost Explorer, so I can see spend per part |
| Budget | `cdebite-monthly`, 15 USD | Emails me at 50 % and 80 % of the limit actually spent, and as soon as the month's forecast goes over 15 USD |
| SNS topic | `cdebite-budget-alerts` | Where the budget sends its alerts; my email subscribes to it by hand |

CI applies this folder after my approval. Its role can create and change these but can't remove them.

## Subscribing my email

My email address isn't in this public repo or in state. I subscribe it once, and AWS sends a link to confirm:

```bash
aws sns subscribe --region eu-central-1 --protocol email --notification-endpoint <my email> \
  --topic-arn "$(aws sns list-topics --region eu-central-1 --query 'Topics[?ends_with(TopicArn, `:cdebite-budget-alerts`)].TopicArn' --output text)"
```

`aws sns list-subscriptions-by-topic --topic-arn <topic ARN>` shows whether the subscription is confirmed.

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
