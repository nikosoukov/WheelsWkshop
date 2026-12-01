/*
  Pre-deployment (runs BEFORE the DACPAC schema changes).
  The RLS security policy is schema-bound to fuel/masterdata tables and to
  sec.user_client (via the predicate function). Drop both so the schema compare
  can alter those tables; Scripts/post/03_rls.sql recreates them at the end of
  the same publish. Deploy in a maintenance window: between pre- and post-deploy
  the tables are briefly unfiltered for anyone who already has SELECT on them
  (SQL consumers only have SELECT on rpt_fuel, which reads the same tables).
*/
DROP SECURITY POLICY IF EXISTS sec.client_scope_policy;
GO
DROP FUNCTION IF EXISTS sec.fn_client_filter;
GO
