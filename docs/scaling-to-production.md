# Scaling to production

My platform is production grade for what it does today: one batch a night, about 30 MB of
source data, one person looking after it. This page is what I'd change, and why, if CDEBite
needed more runs a day, much more data, or a team on call. Kubernetes is out on purpose: every
step below uses managed AWS services or what's already here.

<img src="diagrams/png/scaling_to_production.png" alt="Today versus at scale" width="100%">

## Where today's design stops

| Part | Today | What limits it |
|---|---|---|
| Airflow | One Spot server, LocalExecutor, Postgres in a container | One server is a single point of failure for scheduling (minutes to replace); tasks share 2 vCPUs |
| Airflow's database | Postgres on an EBS volume in zone a, daily dump to S3 | If zone a is down, so is my scheduler until I restore a dump elsewhere |
| Runtime | Switched off between demos | Fine for a capstone, not for daily business use |
| Network | One NAT gateway in one zone | A zone outage cuts the way out |
| Extraction | dlt, full copies of the sheets and couriers every run | Full copies grow linearly; Postgres polling by `updated_at` misses hard deletes |
| Snowflake | One X-Small warehouse for everything | Loads, dbt and analysts' queries queue behind each other |
| Alerts | Slack and email to me | No on-call rota, no escalation |

## What I'd change, in order

### 1. Keep it running, then make it survive a zone

- Leave the runtime on and move the Spot server to On-Demand (or a Savings Plan): Spot is the
  right trade for a nightly batch with retries, not for a scheduler the business relies on.
- Move Airflow's database to **RDS for PostgreSQL, Multi-AZ**: automatic failover to a second
  zone, automated backups, point-in-time restore. About 15 USD a month at the smallest size,
  which is why I didn't today.
- Add a NAT gateway in zone b (the regional NAT can span zones) and let the Auto Scaling group
  use both subnets. With the database in RDS, the server no longer needs a volume pinned to
  zone a.

### 2. Run more work at once

- Swap LocalExecutor for **CeleryExecutor** (workers on their own instances, Redis or SQS as
  the queue), or run Airflow on **ECS Fargate**: scheduler, API server and workers as separate
  services, each scaled on its own. Or hand Airflow itself to **Amazon MWAA** and keep only
  the DAG and image.
- My tasks are already separate commands in their own environments, so moving each one to its
  own container (ECS task per extract, for example) changes the DAG, not the pipeline.

### 3. Handle more data

- Replace polling on `updated_at` with **change data capture** from Postgres (logical
  replication, or AWS DMS into landing), so deletes are captured too and nothing is re-read.
- Make the big facts incremental: process only new rows and merge them in, instead of rebuilding.
- Partition the facts and add clustering keys in Snowflake once tables pass a few hundred GB.
- Use **Snowpipe** for files that arrive through the day instead of one nightly COPY.

### 4. Separate the workloads in Snowflake

- One warehouse per workload (loading, transforming, reporting), each sized and auto-suspended
  on its own, with resource monitors per warehouse and query tags per task.

### 5. Run it as a team

- Alerts to an on-call tool (PagerDuty or Opsgenie) with escalation, Slack for information.
- Data contracts agreed with the source owners, so a schema change is a conversation before it
  is a failed run.
- Separate AWS accounts for dev and prod under AWS Organizations, with the same Terraform.
- Branch protection with at least one required reviewer.

## What already scales

- **Adding a source table** is one entry in `pipeline/sources.yml`.
- **Every step is safe to repeat,** so retries and backfills never duplicate data.
- **Everything is code,** so a second environment is a second set of variables.
- **No stored keys,** so more people and more services don't mean more secrets to rotate.
