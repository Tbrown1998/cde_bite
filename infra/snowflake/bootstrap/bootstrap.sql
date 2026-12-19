-- Account-level setup that only ACCOUNTADMIN may do. Everything else in Snowflake
-- is Terraform in infra/snowflake.
--
-- Run it once in a Snowsight worksheet as ACCOUNTADMIN ("Run All"). Don't paste this
-- file directly: infra/snowflake/bootstrap/render-bootstrap.sh fills in my AWS role ARNs and
-- the credit quota, then prints the SQL to paste.
--
-- Safe to run again: every CREATE is IF NOT EXISTS, and grants and settings that
-- already exist are left as they are. A workload identity can't be changed in place;
-- to change one, drop the user and run this again.

USE ROLE ACCOUNTADMIN;

-- 1. The role Terraform runs as.
--    It can create databases, warehouses, roles, users, integrations and network
--    policies, and it owns everything it creates. It isn't ACCOUNTADMIN: it can't
--    change account settings, billing, the credit monitor below, the users in step 2,
--    or grant itself SYSADMIN, SECURITYADMIN or ACCOUNTADMIN.
CREATE ROLE IF NOT EXISTS TERRAFORM
  COMMENT = 'Terraform in cde_bite (infra/snowflake). Owns every object it creates.';
GRANT ROLE TERRAFORM TO ROLE ACCOUNTADMIN;
GRANT CREATE DATABASE, CREATE WAREHOUSE, CREATE ROLE, CREATE USER,
      CREATE INTEGRATION, CREATE NETWORK POLICY
  ON ACCOUNT TO ROLE TERRAFORM;

-- 2. Users that run Terraform. TYPE = SERVICE: no password, no Snowsight login.
--    Each one signs in with workload identity federation: Snowflake accepts a login
--    only when it is signed by the AWS role named here.
--    The CI roles can only be assumed by GitHub Actions in my repo (OIDC). The
--    admin role is my IAM Identity Center session, which needs my MFA.
--    Role ARNs go in without their IAM path: Snowflake takes the first segment
--    after "role/" as the role name.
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

-- 3. Credit limit for the whole account. Only ACCOUNTADMIN can create or assign a
--    resource monitor. Account admins get an email at 50 and 75 percent (turn on
--    notifications in Snowsight under my profile); at 90 percent warehouses suspend
--    after their running queries finish, at 100 percent they suspend immediately.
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

-- 4. The trial's default warehouse sleeps after 10 minutes; make it 1 minute like mine.
ALTER WAREHOUSE IF EXISTS COMPUTE_WH SET AUTO_SUSPEND = 60;

-- 5. What this created. Expect 3 rows: TYPE = SERVICE and has_password = false.
SHOW USERS
  ->> SELECT "name", "type", "default_role", "has_password"
      FROM $1
      WHERE "name" IN ('CI_TERRAFORM_PLAN', 'CI_TERRAFORM_APPLY', 'LAPTOP_ADMIN');
