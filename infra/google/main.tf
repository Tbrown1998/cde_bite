# Google project for the Sheets source. The service account has no project roles; its JSON
# key is made by hand and kept in SSM, never in state.

provider "google" {
  region = var.region

  default_labels = {
    project     = "cdebite"
    environment = "shared"
    owner       = "tbrown1998"
    managed_by  = "terraform"
    component   = "extract"
    repo        = "cde_bite"
  }
}

# Project IDs can't be reused for 30 days, hence the suffix.
resource "random_id" "suffix" {
  byte_length = 3
}

resource "google_project" "this" {
  # checkov:skip=CKV_GCP_27:Compute API is never enabled here, so no default network exists
  # checkov:skip=CKV2_GCP_5:Single-purpose project with one service account and no data; audit log config not needed
  name            = "cde-bite"
  project_id      = "cde-bite-${random_id.suffix.hex}"
  deletion_policy = "DELETE"
}

resource "google_project_service" "apis" {
  for_each = toset([
    "iam.googleapis.com",
    "sheets.googleapis.com",
    "drive.googleapis.com",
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
