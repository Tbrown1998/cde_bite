# infra/modules/host

**In one sentence:** My production Airflow server: one private Spot instance that replaces itself when it disappears, keeps Airflow's history on its own disk, and backs it up on every stop.

<p align="center"><img src="../../../docs/diagrams/gif/host_lifecycle.gif" alt="Boot, run, stop, replace" width="100%"></p>

<p align="center"><img src="../../../docs/diagrams/gif/reaching_the_host.gif" alt="How I reach the server with no open port" width="50%"></p>

How to read it:

- First picture: left to right, switch on, boot (five steps), run, stop, replace. The disk (cylinder) is re-attached every boot; the backups go to the ops bucket on every stop.
- Second: how my laptop reaches the server through Systems Manager, with no inbound port.

My production Airflow host: one private EC2 instance in Frankfurt that runs the published
pipeline image with Docker Compose, built as an Auto Scaling group of one on Spot.

## Files

| File | What's in it |
|---|---|
| `main.tf` | Works out whether the server should exist, and checks the release is in ECR |
| `launch_template.tf` | What a new server looks like, and the files it's given at first boot |
| `asg.tf` | The Auto Scaling group: how many servers, which types, Spot only |
| `variables.tf`, `outputs.tf`, `versions.tf` | Eighteen inputs, five outputs, provider versions |
| `files/cdebite-host.sh` | The script that does all the work on the server |
| `files/cdebite.service` | Starts it at boot and stops it cleanly at shutdown |
| `files/cdebite-spot-watch.service` | Watches for a Spot interruption |
| `files/cdebite-backup.service`, `files/cdebite-backup.timer` | The daily database backup |

## Everything in state

2 resources. In state each address starts with `module.host.`

| Address | Real name | Why it exists |
|---|---|---|
| `aws_launch_template.airflow` | `cdebite-airflow-host` | The recipe for a server: image, disk, role, firewall and first-boot files. A change makes a new version of it |
| `aws_autoscaling_group.airflow` | `cdebite-airflow-host` | Keeps the number of servers at 1 or 0, from that recipe |

The server itself isn't in state. The Auto Scaling group makes it and replaces it, so Terraform never sees a server disappear as a change to fix.

## What it is

| Piece | Setting | Why |
|---|---|---|
| Auto Scaling group `cdebite-airflow-host` | min = max = desired = 1, subnet `cdebite-private-a` only | Not for scaling: it replaces the instance by itself if Spot takes it back or it fails its health check. Desired capacity is my on/off switch. |
| Purchase option | Spot only, `price-capacity-optimized`, `m7g.large`, `m6g.large`, `m8g.large` | Spot usually costs a fraction of the on-demand price. Three types, so one pool running dry doesn't stop a start. All 2 vCPUs, 8 GiB, Graviton. |
| AMI | `resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64` | EC2 looks up the newest Amazon Linux 2023 at every launch: every instance starts patched, and the template never drifts. |
| Network | No public IP, the `cdebite-airflow-host` security group (no inbound rule, egress 443 and 5432) | Nothing on the internet can open a connection to it. |
| Access | SSM Session Manager and Run Command, no key pair | The SSM agent dials out; I never open a port. |
| Instance metadata | IMDSv2 only, hop limit 2 | Tokens required; the extra hop lets containers on Docker's bridge network reach the instance role. |
| Role | Instance profile `cdebite-airflow-host` (infra/modules/iam) | Pull the image, attach the data volume, read its own secrets, add files to landing, write backups. |
| Root disk | 30 GiB gp3, encrypted (account default key), deleted with the instance | OS, Docker images, swap, dlt's scratch folder. Nothing on it needs to survive. |
| Data volume | `cdebite-airflow-postgres` from infra/modules/storage, attached at boot, mounted at `/data` | Airflow's database, its secrets and the task logs outlive every instance. |
| Release | `image_tag` in `infra/aws/terraform.tfvars` | One ECR image. The image carries its own Compose files, so the host runs exactly what CI built and checked. A new release reaches the next instance, or the running one with `roll`. |

## How a boot goes

The launch template's user data (cloud-init) only writes six files and starts the services.
Everything else happens in `cdebite.service`, which runs on every boot and retries on failure:

1. Install Docker from Amazon Linux, and the Docker Compose plugin from its GitHub release,
   refused unless its SHA-256 matches `compose_sha256`. Add 4 GiB of swap.
2. Find the data volume by its Name tag. If the instance this one replaced still holds it,
   wait until AWS detaches it, then attach it and wait for the NVMe device.
3. Mount it at `/data`. A volume with no file system gets one (only ever on its first use).
4. Log in to ECR, pull the release image, and unpack `docker/` and `scripts/` from it into
   `/opt/cdebite`. Write the host's `.env`: the release image, the instance role for AWS,
   `DBT_TARGET=prod`, Snowflake user `AIRFLOW_HOST`, the DAG unpaused on creation.
5. `scripts/airflow-local.sh up` with `docker/compose.host.yaml` on top, which bind-mounts
   Postgres, the admin password and the task logs from `/data`. Airflow's own secrets
   (`.env.airflow`) live on `/data` too, so they always match the database.

With a fresh database the DAG starts unpaused, and the scheduler starts the most recent
missed 02:00 run straight away. So switching the runtime on runs the pipeline once, then
daily at 02:00 Lisbon for as long as it stays on.

Stopping the service (shutdown, Spot interruption, `roll`) dumps Airflow's database
to `s3://cdebite-ops-*/airflow/pg_dump/`, stops Compose and unmounts the volume.
`cdebite-backup.timer` makes the same dump every day at 05:00 UTC.

`cdebite-spot-watch.service` polls the instance metadata for Spot's two-minute interruption
notice and stops `cdebite.service` the moment it appears, so the backup and the clean
shutdown never race the end of the two minutes.

The host posts to my Slack alerts channel itself (same webhook as the pipeline, read from SSM
with the instance role) when Airflow is up, when it stops, when a boot attempt fails and
when Spot gives notice. A replaced instance shows up as "stopping" from the old one and
"up and running" from the new one.

## The boot script, command by command

`cdebite-host.sh` is installed as `/usr/local/sbin/cdebite-host`. The services call it, and so does [`scripts/airflow-host.sh`](../../../scripts/README.md) from my laptop.

| Command | Called by | What it does |
|---|---|---|
| `install` | `cdebite.service`, before each start | Docker, the Compose plugin (checksum checked), log rotation, swap. Skips what's already there |
| `start` | `cdebite.service` | Attach and mount the disk, pull and unpack the release, start Airflow, tell Slack |
| `stop` | `cdebite.service`, at shutdown | Back up the database, tell Slack, stop Airflow, unmount the disk |
| `backup` | `stop`, the daily timer, or me | `pg_dump` straight into the ops bucket |
| `restore-test` | Me | Restores a backup into a throwaway Postgres and compares its row counts with the live one |
| `watch-spot` | `cdebite-spot-watch.service` | Asks AWS every 5 seconds whether the server is about to be taken back |
| `status` | Me | The release, the disk, the service and the containers |

What happens when a step goes wrong:

- A failed `start` is tried again after 30 seconds, and Slack hears about each failed try. After 5 tries within 2 hours it stops trying and waits for me.
- If the old server still holds the disk, `start` waits up to 15 minutes for it.
- A disk is formatted only if it has no file system at all. That's true once in its life.
- If swap can't be added, the boot carries on without it.
- If the backup at shutdown fails, the shutdown carries on, and Slack says so. The disk still has everything.

## Switching it on and off

`infra/runtime.json` drives both the NAT gateway (infra/modules/network) and this group. Both
are in `infra/aws`, and the host reads the network module's outputs, so Terraform builds the
NAT gateway before the instance needs it.

| `runtime_enabled` | `image_tag` | Result |
|---|---|---|
| `false` | anything | 0 instances, no NAT gateway. The volume, buckets and ECR stay. |
| `true` | `""` | 0 instances: no release named yet. |
| `true` | a commit | 1 instance on that image. |

## Releasing a new image

1. Merge the change; the Image workflow publishes `cdebite-airflow:<commit>` to ECR.
2. Set `image_tag` to that commit's first 12 characters and merge. The plan fails if ECR
   doesn't have that tag. CI writes a new launch template version.
3. The next instance runs it. With the runtime off, that's the next time I switch it on. While
   the host runs, `bash scripts/airflow-host.sh roll` replaces it now: the old instance stops
   first (backup, Compose down, volume detaches), then the new one boots on the new image
   with the same database.

Terraform doesn't start the instance refresh itself: an apply that changes the template and
the desired capacity together would start a refresh while the group is still launching, and
the next apply would fail while a refresh is active. A plain group update can't fail that way.

## Operating it

```bash
bash scripts/airflow-host.sh status          # group, instance, SSM agent, services
bash scripts/airflow-host.sh tunnel          # Airflow UI on http://localhost:8080
bash scripts/airflow-host.sh password        # admin password
bash scripts/airflow-host.sh airflow dags list-runs cdebite_daily
bash scripts/airflow-host.sh boot-log        # what the boot service did
bash scripts/airflow-host.sh roll            # replace the instance (new release or AMI)
bash scripts/airflow-host.sh restore-test    # prove the newest backup restores (throwaway Postgres)
```

`tunnel` and `shell` need the Session Manager plugin for the AWS CLI. On Ubuntu (WSL):

```bash
curl -fsSL -o /tmp/session-manager-plugin.deb \
  https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb
sudo dpkg -i /tmp/session-manager-plugin.deb
session-manager-plugin --version
```

## Inputs and outputs

The ones that change what runs:

| Input | Default | What it sets |
|---|---|---|
| `runtime_enabled` | From `infra/runtime.json` | Whether there's a server |
| `image_tag` | From `infra/aws/terraform.tfvars` | The release. Must be 12 characters of a commit, or empty |
| `instance_types` | `m7g.large`, `m6g.large`, `m8g.large` | What Spot may choose from. All Graviton, 2 vCPUs, 8 GiB |
| `root_volume_gb`, `swap_gb` | `30`, `4` | The throwaway disk and the swap file on it |
| `slack_alerts` | `on` | `off` only writes messages to the log |
| `compose_version`, `compose_sha256` | `v5.8.1` and its checksum | They change together, or the boot refuses the download |
| `ami_parameter` | Newest Amazon Linux 2023, arm64 | The operating system, looked up at each launch |

The rest are names passed on: `name`, `region`, `ssm_prefix`, `snowflake_account`, `snowflake_user` and `snowflake_warehouse`, plus the `network`, `storage` and `iam` outputs.

| Output | Used for |
|---|---|
| `autoscaling_group` | Finding the current server |
| `launch_template_id` | Looking at its versions |
| `image`, `image_digest` | Which release runs. The digest matches the one on Docker Hub |
| `host_running` | Whether the group wants a server right now |

## What it costs

Only while the runtime is on: the Spot instance (a few US cents an hour for these types in
Frankfurt; the EC2 console's Spot pricing history has the current price), 30 GiB of gp3 for
the root disk (about 0.004 USD an hour), and the NAT gateway from infra/modules/network (0.052 USD
an hour plus 0.052 USD per GB). The image layers come from S3 through the free gateway
endpoint, so the 3 GB image pull doesn't go through the NAT gateway. Off, this stack costs
nothing; the data volume (infra/modules/storage) costs the same either way.

## Trade-offs I made

- One instance is a single point of failure for scheduling. If it dies, the group replaces it
  within minutes and the run history is on the volume, so the next scheduled run (or the
  missed one) still happens. A run cut off mid-way leaves its tasks to Airflow's retries.
- An EBS volume lives in one AZ, so the host can only run in eu-central-1a. If that AZ is
  down, so is my scheduler until it's back (or until I restore a `pg_dump` in another AZ).
- Spot can be interrupted with two minutes' warning. For a batch pipeline that runs once a
  day and retries every task, that's a good trade for the Spot discount.
- Docker Compose on one host instead of ECS or EKS: the same Compose setup I run on my
  laptop, nothing new to operate, and far cheaper for one daily run.
- Postgres in a container instead of RDS: about 15 USD a month cheaper. The volume plus daily
  dumps to S3 cover recovery; RDS would add automated backups and Multi-AZ failover.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/modules/network](../network/README.md), [infra/modules/storage](../storage/README.md), [infra/modules/iam](../iam/README.md), [infra/snowflake](../../snowflake/README.md) | Subnet, security group, volume, ECR, instance profile |
| Reads | [infra/runtime.json](../../README.md) | Whether the server exists |
| Pulls | ECR `cdebite-airflow:<image_tag>` ([docker/](../../../docker/README.md)) | The release |
| Runs | [airflow/](../../../airflow/README.md) | The daily DAG, building `prod` |
| Writes | Ops bucket `airflow/pg_dump/` | Airflow database backups |
| Alerts | Slack | Up, stopping, failed boot, Spot notice |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `status`: no instance | Runtime off, or `image_tag` empty | `cat infra/runtime.json`; `infra/aws/terraform.tfvars` | Switch on with a release named |
| Slack: boot attempt failed | A boot step failed | `bash scripts/airflow-host.sh boot-log` | Fix the step's cause, then `roll` |
| Boot waits on the volume | Old instance still holds it | `status` | Wait; AWS detaches it when the old one stops |
| Spot can't launch | No Spot capacity in zone a for the three types | Auto Scaling activity in the console | Wait, or add another type to the launch template |
| Run history gone after a replace | The volume was formatted or replaced | `boot-log` shows mkfs | Restore the newest `pg_dump` ([runbook](../../../docs/operations.md#recovery-runbook)) |
| `tunnel` fails | Session Manager plugin missing, or agent offline | `session-manager-plugin --version`; `status` | Install the plugin; check NAT |
