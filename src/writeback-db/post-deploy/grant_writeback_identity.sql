/*
  Grants for the identity that runs nb_writeback_bronze_to_sql: the workspace identity of
  {ENV}-Shared-INGESTION-ENGINE (its display name = the workspace name). Same script for both targets.
  Run AFTER the dacpac publish, connected as a Microsoft Entra admin of the server (Azure SQL) or a workspace
  Admin/Member (SQL database in Fabric). deploy/sql/deploy_sql.sh / .ps1 run it with these SQLCMD variables:

    IdentityName         workspace identity display name, e.g. DEV-Shared-INGESTION-ENGINE
    CreateUserMode       external_provider (default; you are signed in as an Entra USER)
                         sid  (you are signed in as a SERVICE PRINCIPAL, e.g. CI: FROM EXTERNAL PROVIDER needs a
                               directory lookup a service principal cannot do without Directory Readers - so the user
                               is created from the application (client) id instead)
    IdentityAppId        application (client) id of the workspace identity (sid mode only; bootstrap writes it to
                         config/resolved.<ENV>.json -> workspaces.ingestion_engine.identity.applicationId)
    ExtraPrincipalName   optional Entra user/group for interactive notebook runs (e.g. the engineers group);
                         '' = none. Always created FROM EXTERNAL PROVIDER (run interactively as an Entra user).

  Permissions granted: db_datareader, db_datawriter, EXECUTE on schema wb (MERGE / log procedures), and ALTER on
  schema wb_stg because the Spark connector's truncate option issues TRUNCATE TABLE, which needs ALTER.
  SQL database in Fabric: workspace Admin/Member/Contributor already have full access through Fabric permissions;
  the explicit user + grants make the least-privilege intent visible and are required for Azure SQL.
*/
SET NOCOUNT ON;

IF N'$(IdentityName)' = N''
    THROW 53000, 'SQLCMD variable IdentityName is empty.', 1;

-- 1. the workspace identity as a database user
IF DATABASE_PRINCIPAL_ID(N'$(IdentityName)') IS NULL AND '$(CreateUserMode)' <> 'sid'
    CREATE USER [$(IdentityName)] FROM EXTERNAL PROVIDER;

IF DATABASE_PRINCIPAL_ID(N'$(IdentityName)') IS NULL AND '$(CreateUserMode)' = 'sid'
BEGIN
    DECLARE @app_id uniqueidentifier = TRY_CAST('$(IdentityAppId)' AS uniqueidentifier);
    DECLARE @sql nvarchar(max);
    IF @app_id IS NULL
        THROW 53001, 'CreateUserMode=sid needs IdentityAppId (application/client id of the workspace identity).', 1;
    SET @sql = N'CREATE USER ' + QUOTENAME(N'$(IdentityName)') + N' WITH SID = '
             + CONVERT(nvarchar(64), CONVERT(varbinary(16), @app_id), 1) + N', TYPE = E;';
    EXEC sys.sp_executesql @sql;
END
GO

-- 2. least privilege for the writeback run
ALTER ROLE [db_datareader] ADD MEMBER [$(IdentityName)];
ALTER ROLE [db_datawriter] ADD MEMBER [$(IdentityName)];
GRANT EXECUTE ON SCHEMA::[wb] TO [$(IdentityName)];
GRANT ALTER ON SCHEMA::[wb_stg] TO [$(IdentityName)];
GO

-- 3. optional interactive principal (demo presenter / engineers group on Azure SQL)
IF N'$(ExtraPrincipalName)' <> N''
BEGIN
    DECLARE @p sysname = N'$(ExtraPrincipalName)';
    DECLARE @g nvarchar(max);
    IF DATABASE_PRINCIPAL_ID(@p) IS NULL
    BEGIN
        SET @g = N'CREATE USER ' + QUOTENAME(@p) + N' FROM EXTERNAL PROVIDER;';
        EXEC sys.sp_executesql @g;
    END
    SET @g = N'ALTER ROLE [db_datareader] ADD MEMBER ' + QUOTENAME(@p) + N'; '
           + N'ALTER ROLE [db_datawriter] ADD MEMBER ' + QUOTENAME(@p) + N'; '
           + N'GRANT EXECUTE ON SCHEMA::[wb] TO ' + QUOTENAME(@p) + N'; '
           + N'GRANT ALTER ON SCHEMA::[wb_stg] TO ' + QUOTENAME(@p) + N';';
    EXEC sys.sp_executesql @g;
END
GO

SELECT dp.name AS principal_name, dp.type_desc,
       STRING_AGG(r.name, ', ') AS roles
FROM sys.database_principals AS dp
LEFT JOIN sys.database_role_members AS rm ON rm.member_principal_id = dp.principal_id
LEFT JOIN sys.database_principals AS r ON r.principal_id = rm.role_principal_id
WHERE dp.name IN (N'$(IdentityName)', N'$(ExtraPrincipalName)')
GROUP BY dp.name, dp.type_desc;
GO
