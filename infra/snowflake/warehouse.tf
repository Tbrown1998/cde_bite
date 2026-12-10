# One X-Small warehouse for loading, dbt and reporting. Credits are billed per second
# while it runs (60 seconds minimum each time it resumes), so one warehouse that
# sleeps quickly costs less than one per workload.
#
# The credit limit is an account-level resource monitor in bootstrap/bootstrap.sql:
# only ACCOUNTADMIN can create or assign resource monitors, and CI never gets ACCOUNTADMIN.

resource "snowflake_warehouse" "main" {
  name                                = "CDEBITE_WH"
  warehouse_size                      = var.warehouse_size
  auto_suspend                        = var.warehouse_auto_suspend_seconds
  auto_resume                         = "true"
  initially_suspended                 = true
  statement_timeout_in_seconds        = var.statement_timeout_seconds
  statement_queued_timeout_in_seconds = 600
  comment                             = "Loads, dbt builds and reports. ${local.managed}"
}
