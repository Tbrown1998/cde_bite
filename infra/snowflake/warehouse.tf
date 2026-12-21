# One X-Small warehouse for everything. The credit limit is in bootstrap.sql (ACCOUNTADMIN only).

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
