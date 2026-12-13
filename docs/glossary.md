# Glossary

Every technical word used in this repo, in plain language, grouped by topic. Links go to the
official documentation.

## Data and modelling

| Word | What it means here |
|---|---|
| Source | A system I copy data from: Supabase, the bootcamp S3 bucket, Google Sheets |
| Extract | Copying data out of a source |
| Pipeline | The chain of steps that moves data from the sources to the report |
| Batch | Processing a chunk of data at a set time (mine runs once a night), as opposed to row by row as it happens |
| Incremental | Only processing what changed since the last run |
| Cursor | The column that tells me what changed, like `updated_at`; the pipeline remembers its highest value |
| Full copy (full refresh) | Copying the whole table every run, because it has no cursor |
| Idempotent (safe to repeat) | Running a step twice gives the same result as running it once |
| Parquet | A compressed file format that stores data by column, with types; fast to load and small |
| Landing | My S3 bucket where raw files land exactly as extracted, never changed |
| Medallion layers | Bronze (raw copy), silver (cleaned), gold (ready for reporting) |
| Bronze | Snowflake tables holding every row exactly as it arrived, plus where and when it came from |
| Silver | Cleaned tables: right types, tidy text, repeats removed, sources joined |
| Gold | Tables shaped for reporting: the star schema |
| Star schema | A fact table in the middle, joined to dimension tables around it, like a star |
| Fact | A table of business events with numbers, like orders or deliveries |
| Dimension | A table that describes the events, like restaurants, couriers or dates |
| Grain | What one row in a fact means ("one row per order") |
| Surrogate key | An ID I generate for a dimension row, separate from the source's own ID |
| SCD2 (slowly changing dimension, type 2) | Keeping every version of a row with the dates it was valid, so old orders show the restaurant as it was then |
| Bus matrix | A grid of which facts share which dimensions |
| Data contract | A promise about a table's columns and types that the build enforces |
| Freshness | How recent a source's newest data is |
| Backfill | Running the pipeline for a past day |

## Tools in the pipeline

| Word | What it means here |
|---|---|
| [dlt](https://dlthub.com/docs/intro) | A Python library that extracts data from a source and writes it to files, remembering where it stopped |
| [Snowflake](https://docs.snowflake.com/) | A cloud data warehouse: stores the tables and runs the SQL |
| Warehouse (Snowflake) | The compute that runs queries; mine is the smallest size and sleeps after 60 idle seconds |
| [COPY INTO](https://docs.snowflake.com/en/sql-reference/sql/copy-into-table) | The Snowflake command that loads files into a table; it remembers files it loaded |
| Stage | A Snowflake pointer to a folder of files, here my landing bucket |
| Storage integration | The Snowflake object that holds the AWS role it may use to read my bucket |
| Schema evolution | Snowflake adding new columns by itself when a file has them |
| Resource monitor | A Snowflake limit on credits spent per month |
| Network policy | A Snowflake rule about which IP addresses a user may sign in from |
| [dbt](https://docs.getdbt.com/docs/introduction) | A tool that builds tables from SQL files in dependency order and tests them |
| Model (dbt) | One SQL file that becomes one table or view |
| Test (dbt) | A query that must return no rows; if it does, the data broke a rule |
| [Elementary](https://docs.elementary-data.com/) | A dbt package that records every run and test result, and makes a report from them |
| [Airflow](https://airflow.apache.org/docs/apache-airflow/stable/index.html) | A scheduler that runs tasks in order, with retries, and shows every run in a web UI |
| DAG | Airflow's word for a pipeline: tasks and the arrows between them |
| Task | One step in a DAG, like "extract the orders table" |
| Branch | A task that decides which way the run goes next |
| Pool | An Airflow limit on how many tasks of one kind run at once |
| Setup and teardown | Tasks that run first and last; teardown runs even after a failure |
| XCom | The small result a task hands to later tasks |
| [Cosmos](https://astronomer.github.io/astronomer-cosmos/) | A library that turns a dbt project into Airflow tasks, one per model and test |
| [Power BI](https://learn.microsoft.com/en-us/power-bi/) | Microsoft's reporting tool; reads gold |

## Containers

| Word | What it means here |
|---|---|
| Docker image | A packaged copy of a program and everything it needs, which runs the same anywhere |
| Container | A running copy of an image |
| [Docker Compose](https://docs.docker.com/compose/) | A file that starts several containers together (Postgres plus Airflow's services) |
| Registry | Where images are stored: ECR (private, AWS) and Docker Hub (public) |
| Digest | The fingerprint of an image's exact contents; same digest, same image |
| Multi-platform image | One image name that holds versions for Intel/AMD (amd64) and ARM (arm64) machines |

## AWS

| Word | What it means here |
|---|---|
| Region | A group of AWS data centres; mine is Frankfurt, `eu-central-1` |
| Availability zone | One data centre inside a region (`eu-central-1a`, `1b`) |
| [VPC](https://docs.aws.amazon.com/vpc/latest/userguide/what-is-amazon-vpc.html) | My own private network inside AWS |
| Subnet | A slice of the VPC in one zone; mine are all private |
| Private subnet | A subnet with no direct route from the internet |
| NAT gateway | Lets servers in private subnets start connections out, never the reverse |
| Elastic IP | A fixed public IP address; my NAT's outgoing address |
| Internet gateway | The VPC's door to the internet; only the NAT uses it |
| Gateway endpoint | A private, free route to S3 from inside the VPC |
| Security group | A firewall around a server; mine allows no inbound traffic |
| Flow logs | A record of every network connection |
| [EC2](https://docs.aws.amazon.com/ec2/) | Virtual servers |
| Spot instance | A spare EC2 server at a large discount that AWS can take back with 2 minutes' notice |
| Auto Scaling group | Keeps a set number of servers running, replacing any that disappear; mine keeps one |
| Launch template | The recipe for a new server: type, disk, network, boot script |
| AMI | The operating system image a server starts from (Amazon Linux 2023) |
| EBS volume | A network disk attached to a server; my data volume outlives every server |
| IMDSv2 | The safer version of the server's metadata service, where it gets its temporary credentials |
| [S3](https://docs.aws.amazon.com/s3/) | Object storage: my landing, ops, state and flow log buckets |
| [ECR](https://docs.aws.amazon.com/ecr/) | AWS's private image registry |
| [IAM](https://docs.aws.amazon.com/iam/) role | A set of permissions something can take on for a short while; no password |
| Instance profile | How a server takes on its IAM role |
| Permissions boundary | A cap on what a role can ever be given, whatever its own policy says |
| External ID | A secret value another account must present to use my role (stops a "confused deputy") |
| [KMS](https://docs.aws.amazon.com/kms/) key | An encryption key AWS holds for me; data can only be read by roles allowed to use it |
| SSM Parameter Store | Where my secrets live, encrypted |
| Session Manager | Opens a shell or a port forward to a server without SSH or an open port |
| Identity Center (SSO) | How I sign in to AWS: one login, short sessions |
| AWS Budgets | Emails me when spending heads past a limit |
| Cost allocation tags | Labels on every resource that split the bill by project and component |
| Access Analyzer | Flags anything in my account shared outside it |

## Security and sign-in

| Word | What it means here |
|---|---|
| OIDC token | A short-lived signed note from GitHub saying "this job runs in this repo on this branch"; AWS swaps it for a one-hour session |
| Workload identity federation | Signing in to Snowflake with an AWS-signed request instead of a password |
| Least privilege | Every role gets only what its one job needs |
| Allowlist | A list of the only addresses or identities allowed in |
| Secret | A password, key or token; never in Git, never in an image |

## Delivery

| Word | What it means here |
|---|---|
| [Terraform](https://developer.hashicorp.com/terraform/docs) | Code that describes cloud resources; it creates and changes them to match |
| Stack | One Terraform folder with its own state |
| State | Terraform's record of what it created; kept encrypted in S3 |
| Plan | Terraform's preview of what it would change |
| Apply | Making the change |
| Drift | When the real resources no longer match the code |
| CI/CD | Continuous integration (check every change automatically) and continuous delivery (ship it automatically once approved) |
| [GitHub Actions](https://docs.github.com/en/actions) | GitHub's CI/CD: runs my checks and deployments |
| Pull request | A proposed change, checked and reviewed before it joins `main` |
| Squash merge | Joining a pull request to `main` as one commit |
| Ruleset | GitHub rules for `main`: no direct pushes, checks must pass |
| Required check | A CI job that must be green before merging |
| [pre-commit](https://pre-commit.com/) | Runs the quality checks on my laptop before each commit |
| gitleaks | Scans for secrets accidentally committed |
| Checkov | Scans Terraform, workflows and Dockerfiles for insecure settings |
| Runtime switch | `infra/runtime.json`: on creates the NAT gateway and the server, off destroys them |
