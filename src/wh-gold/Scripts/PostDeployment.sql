/*
  Post-deployment (runs AFTER the DACPAC schema changes). Idempotent.
  SQLCMD variables (declared in wh_gold.sqlproj, override with /v:Name=Value):
    $(EtlPrincipalName)   identity that runs the load procs (pipeline connection identity)
    $(SqlConsumersGroup)  Entra group of SQL-tool users (Qlik/Tableau/CQT/ad-hoc)
    $(EngineersGroup)     Entra group of data engineers (UNMASK)
    $(RlsBypassGroup)     Entra group that may see ALL rows (data stewards; DEV: engineers)
    $(DeploySpName)       display name of the deployment service principal (runs smoke tests)
*/
:r ./post/01_unknown_members.sql
:r ./post/02_dim_date.sql
:r ./post/03_rls.sql
:r ./post/04_ddm.sql
:r ./post/05_roles_and_grants.sql
