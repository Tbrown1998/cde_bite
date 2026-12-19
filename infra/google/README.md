# infra/google

**In one sentence:** The Google Cloud side of my Sheets source: a small project with the Sheets and Drive APIs switched on, and one service account that can read only the four sheets shared with it.

<p align="center"><img src="../../docs/diagrams/gif/extraction.gif" alt="How each source is extracted into landing" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/extraction.png) · Source: [extraction.mmd](../../docs/diagrams/src/extraction.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- The green Sheets icon is the source this folder makes reachable.
- Moving blue arrows: dlt on the server reading each source and writing Parquet files to landing.

## What's here

| Resource | Name | Settings |
|---|---|---|
| Project | `cde-bite-<suffix>` | Random suffix, so I can delete and rebuild it (Google keeps deleted IDs for 30 days) |
| APIs | IAM, Sheets, Drive | Only what dlt needs. Compute is never switched on, so no default network exists |
| Service account | `cdebite-sheets-reader` | No project roles at all. It can read a sheet only because I shared that sheet with it as Viewer |
| `cleanup.sh` | | Deletes stray `cde-bite` projects left by failed attempts; asks me to type DELETE first |

The JSON key is made by hand in the Google console and saved straight into SSM as `/cdebite/shared/google/sheets_sa_key`, on my data key. Terraform never sees it, so it is never in state.

## Running it

```bash
aws sso login                              # the state lives in S3
gcloud auth application-default login
cd infra/google
terraform init -backend-config=../backend.hcl
terraform apply
terraform output service_account_email     # share each sheet with this address as Viewer
```

Laptop only: CI has no Google credentials.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Used by | [pipeline/extract/](../../pipeline/extract/README.md) Sheets pipeline | The service account's key (from SSM) |
| Key stored in | AWS SSM `/cdebite/shared/google/` | The key and the sheet IDs |
| Listed in | [pipeline/sources.yml](../../pipeline/sources.md) | Source `sheets`, four tables |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Sheets extract fails with `403` | A sheet isn't shared with the service account | The extract task log names the sheet | Share the sheet with the `terraform output` address as Viewer |
| `invalid_grant` or `Invalid JWT` | The key was deleted or disabled in Google | Google console, service account, Keys | Make a new key, save it to SSM, delete the old one |
| `API has not been used in project` | An API was switched off | `gcloud services list --project <id>` | `terraform apply` here |
