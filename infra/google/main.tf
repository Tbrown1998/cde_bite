# Google side of the CDEBite Sheets source.
# Creates a project, the APIs my dlt Sheets pipeline needs, and a service account with NO project roles.
# I create the JSON key by hand and store it in SSM, so it never lands in Terraform state.

provider "google" {
  region = var.region

  # GCP labels must be lowercase, so they mirror my AWS tag standard in lowercase.
  default_labels = {
    project     = "cdebite"
    environment = "shared"
    owner       = "tbrown1998"
    managed_by  = "terraform"
    component   = "extract"
    repo        = "cde_bite"
  }
}

# Project IDs are global and can't be reused for 30 days after deletion,
# so a random suffix lets me destroy and rebuild freely.
resource "random_id" "suffix" {
  byte_length = 3
}

resource "google_project" "this" {
  # checkov:skip=CKV_GCP_27:Compute API is never enabled here, so no default network exists
  # checkov:skip=CKV2_GCP_5:Single-purpose project with one service account and no data; audit log config not needed
  name            = "cde-bite"
  project_id      = "cde-bite-${random_id.suffix.hex}"
  deletion_policy = "DELETE" # default is PREVENT; I want to be able to tear it down
}

resource "google_project_service" "apis" {
  for_each = toset([
    "iam.googleapis.com",    # needed to create the service account
    "sheets.googleapis.com", # dlt reads sheet contents
    "drive.googleapis.com",  # dlt lists and opens shared files
  ])

  project            = google_project.this.project_id
  service            = each.key
  disable_on_destroy = false
}

resource "google_service_account" "sheets_reader" {
  project      = google_project.this.project_id
  account_id   = "cdebite-sheets-reader"
  display_name = "CDEBite Sheets reader"
  description  = "Reads the 4 CDEBite sheets for the dlt Sheets pipeline. No project roles; access comes from sharing each sheet as Viewer."

  depends_on = [google_project_service.apis]
}
