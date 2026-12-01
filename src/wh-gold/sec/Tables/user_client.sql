-- Entitlements as DATA: one row per (user, client). The SAME table drives
-- warehouse RLS (sec.fn_client_filter) and the semantic-model role ClientScope.
-- Store user_upn in LOWER CASE: the warehouse default collation is case-sensitive
-- (Latin1_General_100_BIN2_UTF8) and the predicate compares to LOWER(USER_NAME()).
CREATE TABLE [sec].[user_client]
(
    [user_upn]   varchar(256) NOT NULL,
    [client_bk]  varchar(20)  NOT NULL,
    [granted_by] varchar(256) NULL,
    [granted_at] datetime2(6) NOT NULL
);
GO
ALTER TABLE [sec].[user_client] ADD CONSTRAINT [PK_user_client] PRIMARY KEY NONCLUSTERED ([user_upn], [client_bk]) NOT ENFORCED;
GO
