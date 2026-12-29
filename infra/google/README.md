# infra/google

**In one sentence:** The Google Cloud side of my Sheets source: a small project with the Sheets and Drive APIs switched on, and one service account that can read only the four sheets shared with it.

<p align="center"><img src="../../docs/diagrams/gif/extraction.gif" alt="How each source is extracted into landing" width="90%"></p>

How to read it:

- The green Sheets icon is the source this folder makes reachable.
- Moving blue arrows: dlt on the server reading each source and writing Parquet files to landing.

## Files

| File | What's in it |
|---|---|
| `backend.tf` | This root's state key, `google/terraform.tfstate` (in the same AWS bucket as the others) |
| `providers.tf` | Versions, and the Google provider with its region and labels |
| `main.tf` | The project, its APIs and the service account |
| `variables.tf`, `outputs.tf` | One input, two outputs |
| `cleanup.sh` | Deletes stray `cde-bite` projects left by failed attempts. It lists them and asks me to type DELETE first |

## Everything in state

6 resources:

| Address | Real name | Why it exists |
|---|---|---|
| `random_id.suffix` | 6 characters | Google keeps a deleted project's ID for 30 days, so a rebuild needs a new one |
| `google_project.this` | `cde-bite-<suffix>` | A project of its own, so nothing else shares its access or its quota |
| `google_project_service.apis["iam.googleapis.com"]` | IAM API | Needed to create the service account |
| `google_project_service.apis["sheets.googleapis.com"]` | Sheets API | Reads the cells |
| `google_project_service.apis["drive.googleapis.com"]` | Drive API | The Sheets library I use asks for read access to Drive as well |
| `google_service_account.sheets_reader` | `cdebite-sheets-reader` | The account my pipeline signs in as |

Only those three APIs are switched on. Compute is not, so Google never creates a default network in the project.

## How access works

1. Terraform creates the service account and gives it no role in the project. On its own it can read nothing.
2. I share each of the four sheets with its email address as Viewer. That share is the only access it has.
3. I make its JSON key by hand in the Google console and save it straight to SSM as `/cdebite/shared/google/sheets_sa_key`, encrypted with my data key.
4. At run time the extract reads the key from SSM, keeps it in memory, and signs in.

The key is made by hand for a reason. A key made by Terraform would be stored in the state file, where anyone who can read state could copy it.

If the key ever leaked, it would open four sheets, read only, until I delete it in the console.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `region` | `europe-west3` | Google's Frankfurt region. Nothing here runs in a region yet, so it's only the default |

| Output | Used for |
|---|---|
| `service_account_email` | The address I share each sheet with |
| `project_id` | `gcloud` commands, such as listing the APIs that are on |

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
| Listed in | [pipeline/sources.yml](../../pipeline/README.md#sourcesyml) | Source `sheets`, four tables |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Sheets extract fails with `403` | A sheet isn't shared with the service account | The extract task log names the sheet | Share the sheet with the `terraform output` address as Viewer |
| `invalid_grant` or `Invalid JWT` | The key was deleted or disabled in Google | Google console, service account, Keys | Make a new key, save it to SSM, delete the old one |
| `API has not been used in project` | An API was switched off | `gcloud services list --project <id>` | `terraform apply` here |
