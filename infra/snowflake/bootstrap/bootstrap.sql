-- ACCOUNTADMIN-only setup. Don't paste this file: render-bootstrap.sh fills in the role
-- ARNs and quota. Safe to rerun. A workload identity can't be changed in place: drop the
-- user and rerun.

USE ROLE ACCOUNTADMIN;

-- 1. The role Terraform runs as. Not ACCOUNTADMIN: no account settings, billing or
--    monitor, and it can't grant itself admin roles.
CREATE ROLE IF NOT EXISTS TERRAFORM
  COMMENT = 'Terraform in cde_bite (infra/snowflake). Owns every object it creates.';
GRANT ROLE TERRAFORM TO ROLE ACCOUNTADMIN;
GRANT CREATE DATABASE, CREATE WAREHOUSE, CREATE ROLE, CREATE USER,
      CREATE INTEGRATION, CREATE NETWORK POLICY
  ON ACCOUNT TO ROLE TERRAFORM;

-- 2. Terraform's service users, each mapped to one AWS role. ARNs without the IAM path:
--    Snowflake reads the segment after "role/" as the name.
CREATE USER IF NOT EXISTS CI_TERRAFORM_PLAN
  TYPE = SERVICE
  WORKLOAD_IDENTITY = (TYPE = AWS ARN = '{{PLAN_ROLE_ARN}}')
  DEFAULT_ROLE = TERRAFORM
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'terraform plan in GitHub Actions (AWS role cdebite-github-plan).';
GRANT ROLE TERRAFORM TO USER CI_TERRAFORM_PLAN;

CREATE USER IF NOT EXISTS CI_TERRAFORM_APPLY
  TYPE = SERVICE
  WORKLOAD_IDENTITY = (TYPE = AWS ARN = '{{APPLY_ROLE_ARN}}')
  DEFAULT_ROLE = TERRAFORM
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'terraform apply in GitHub Actions after my approval (AWS role cdebite-github-apply).';
GRANT ROLE TERRAFORM TO USER CI_TERRAFORM_APPLY;

CREATE USER IF NOT EXISTS LAPTOP_ADMIN
  TYPE = SERVICE
  WORKLOAD_IDENTITY = (TYPE = AWS ARN = '{{ADMIN_ROLE_ARN}}')
  DEFAULT_ROLE = SYSADMIN
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'Me from my laptop through my AWS SSO session: checks and local terraform plan.';
GRANT ROLE TERRAFORM TO USER LAPTOP_ADMIN;
GRANT ROLE SYSADMIN TO USER LAPTOP_ADMIN;

-- 3. Account credit monitor: notify at 50/75 %, suspend at 90 %, suspend now at 100 %.
CREATE RESOURCE MONITOR IF NOT EXISTS CDEBITE_MONTHLY
  WITH CREDIT_QUOTA = {{CREDIT_QUOTA}}
  FREQUENCY = MONTHLY
  START_TIMESTAMP = IMMEDIATELY
  TRIGGERS
    ON 50 PERCENT DO NOTIFY
    ON 75 PERCENT DO NOTIFY
    ON 90 PERCENT DO SUSPEND
    ON 100 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR CDEBITE_MONTHLY SET CREDIT_QUOTA = {{CREDIT_QUOTA}};
ALTER ACCOUNT SET RESOURCE_MONITOR = CDEBITE_MONTHLY;
GRANT MONITOR ON RESOURCE MONITOR CDEBITE_MONTHLY TO ROLE TERRAFORM;

-- 4. Trial default warehouse sleeps after 1 minute.
ALTER WAREHOUSE IF EXISTS COMPUTE_WH SET AUTO_SUSPEND = 60;

-- 5. Expect 3 rows, TYPE = SERVICE, has_password = false.
SHOW USERS
  ->> SELECT "name", "type", "default_role", "has_password"
      FROM $1
      WHERE "name" IN ('CI_TERRAFORM_PLAN', 'CI_TERRAFORM_APPLY', 'LAPTOP_ADMIN');
