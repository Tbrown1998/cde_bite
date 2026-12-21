# Troubleshooting map

When something is wrong, start from what I can see, find the layer, confirm the cause with
one command, then fix it. Every layer's README has its own "When it breaks" table with more
detail; this page is the index to all of them.

<img src="diagrams/png/troubleshooting_map.png" alt="Troubleshooting map" width="100%">

<sub>Source: [troubleshooting_map.mmd](diagrams/src/troubleshooting_map.mmd)</sub>

## First three questions

1. **Did the run happen at all?** Look in Slack for the 02:00 Lisbon summary. No summary means
   the server isn't running or Airflow isn't scheduling: go to [the server](#the-server).
2. **Which task failed?** The Slack alert names it, for example `supabase.orders.extract`. The
   first word is the source, the second the table, the third the step. Go to that step's
   section below.
3. **What does the audit say?**

   ```sql
   -- the last 10 runs, newest first
   select run_id, status, started_at, duration_seconds, failed_tasks,
          rows_extracted, files_loaded, files_skipped, image_version
   from cdebite_raw.audit.pipeline_runs
   order by started_at desc
   limit 10;
   ```

## Where things run, and how to look

| To see | Command |
|---|---|
| Is the server up, and are its services healthy? | `bash scripts/airflow-host.sh status` |
| Airflow's UI (task logs, graph, retries) | `bash scripts/airflow-host.sh tunnel`, then http://localhost:8080 |
| What the server did when it booted | `bash scripts/airflow-host.sh boot-log` |
| The last runs from the command line | `bash scripts/airflow-host.sh airflow dags list-runs cdebite_daily` |
| A shell on the server | `bash scripts/airflow-host.sh shell` |

## By layer

### The server

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| No Slack summary after 02:00 Lisbon | Runtime is off | `cat infra/runtime.json` | Switch it on through a pull request (it runs the missed day as soon as it starts) |
| No summary, runtime on | Server failed to boot | `bash scripts/airflow-host.sh status`, then `boot-log` | Read the failing step; `bash scripts/airflow-host.sh roll` starts a fresh server |
| Slack: "boot attempt failed" | A boot step failed (Docker install, volume attach, image pull) | `boot-log` names the step | Fix its cause, then `roll` |
| Slack: "Spot gave notice" | AWS took the Spot capacity back | Nothing to do | The group starts a replacement; it re-attaches the disk and carries on |
| Server keeps waiting for the volume | The old server still holds it | `status` shows the attachment | It waits until AWS detaches it; if stuck, stop the old instance |

More: [infra/modules/host](../infra/modules/host/README.md#when-it-breaks), [operations.md](operations.md#recovery-runbook).

### Extract (`<source>.<table>.extract`)

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Supabase: authentication failed | Password changed | Task log | New value in SSM `/cdebite/shared/supabase/credentials`, clear the task |
| Bootcamp S3: AccessDenied or InvalidAccessKeyId | Bootcamp key rotated or revoked | Task log | New key in SSM `bootcamp/*`, clear the task |
| Sheets: 403 or 404 | Sheet unshared from the service account, or its ID changed | Task log | Reshare with the service account, or update `google/sheet_ids` |
| Timeouts on every source | No route out (NAT gateway missing) | [networking.md](networking.md#when-it-breaks) | Runtime on, NAT present |

More: [pipeline/extract/](../pipeline/extract/README.md#when-it-breaks).

### Load (`<source>.<table>.load`)

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Snowflake refuses the login | IP not allowed, or workload identity mismatch | Task log | [networking.md](networking.md#allowlists-who-trusts-my-fixed-ip), [security.md](security.md#when-it-breaks) |
| Task green, but `files_skipped` > 0 | A file couldn't be read | Query below | Fix the cause; the file retries by itself next run |
| Stage error: access denied to S3 | Snowflake's role trust or external ID changed | `DESC INTEGRATION CDEBITE_LANDING_S3` in Snowsight | Re-apply `infra/aws` with the right `snowflake_iam_user_arn` |

```sql
-- files still out of bronze
select run_id, bronze_table, file_name, first_error, recorded_at
from cdebite_raw.audit.file_loads
where status <> 'LOADED'
qualify row_number() over (partition by bronze_table, file_name order by recorded_at desc) = 1
order by recorded_at desc;
```

More: [pipeline/load/](../pipeline/load/README.md#when-it-breaks).

### Freshness (`check_freshness`)

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Fails after 2 tries, gold not built | A full-copy source didn't load today | The task log names the tables | Find why its load didn't run (an earlier failure?), clear that load, then clear `check_freshness` |

### dbt (`dbt.*`)

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| A test task failed | The data broke a rule | `select * from cdebite_prod.test_failures.<test name>` | Fix the data or the rule; gold kept yesterday's version meanwhile |
| A model task failed | SQL error, or a contract mismatch | Task log | Fix the model in a pull request (`dbt-pr-build` proves it first) |
| Many tasks "upstream_failed" | One failure upstream | The first red task in the graph | Fix that one; clearing it reruns everything after it |

More: [dbt/](../dbt/README.md#when-it-breaks).

### Gold shows odd numbers

1. Was last night's run green? (audit query above)
2. Did a dbt test fail? Then the facts after it kept yesterday's version.
3. Did every source bring new rows? (`AUDIT.FILE_LOADS` for last night)

### Delivery and infrastructure

| Symptom | Go to |
|---|---|
| Pull request can't merge | [ci-cd.md](ci-cd.md#when-it-breaks) |
| Terraform apply fails | [infra/](../infra/README.md#when-it-breaks) |
| Budget email | [infra/modules/account](../infra/modules/account/README.md#when-it-breaks) |

## After any fix

- Clear the failed task in Airflow: it reruns with everything after it, and the audit row is
  updated in place. Every step is safe to repeat.
- Or wait for the next 02:00 run: dlt picks up everything since the last good run.
