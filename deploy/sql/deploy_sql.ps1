<#
.SYNOPSIS
  Build the SQL projects (dacpac) and publish them with SqlPackage using an Entra access token,
  then run the seed / grant scripts. PowerShell 7 equivalent of deploy_sql.sh. Illustrative - validate in DEV first.

.DESCRIPTION
  Writeback (environments.<ENV>.writeback): ONE dacpac, two targets. target_kind fabric_sqldb publishes as is;
  azure_sql adds /p:AllowIncompatiblePlatform=True. Then post-deploy/grant_writeback_identity.sql creates the
  INGESTION-ENGINE workspace identity user (WITH SID by default whenever bootstrap resolved the identity app id;
  override with $env:WB_CREATE_USER_MODE = 'external_provider' | 'sid').
  Sign-in: az login. Keep your own account OUT of the SQL consumers group (DENY on schema sec, error 373).

.EXAMPLE
  ./deploy/sql/deploy_sql.ps1 -Env DEV
  ./deploy/sql/deploy_sql.ps1 -Env QA -SkipBuild
  ./deploy/sql/deploy_sql.ps1 -Env DEV -Target wh_gold -SeedSecurity
  ./deploy/sql/deploy_sql.ps1 -Env DEV -Target sqldb_writeback
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('DEV', 'QA', 'PROD')][string]$Env,
    [switch]$SkipBuild,
    [switch]$SkipSeed,
    [switch]$SeedSecurity,
    [switch]$SkipWritebackGrants,
    [ValidateSet('all', 'wh_gold', 'sqldb_control', 'sqldb_writeback')][string]$Target = 'all',
    [string]$Python = 'python'
)
$ErrorActionPreference = 'Stop'
$KitRoot  = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$Resolved = Join-Path $KitRoot "config/resolved.$Env.json"
if (-not (Test-Path $Resolved)) { throw "Missing $Resolved - run deploy/bootstrap/bootstrap_fabric.py --env $Env first" }
$r = Get-Content $Resolved -Raw | ConvertFrom-Json
$RunSql = Join-Path $KitRoot 'deploy/sql/run_sql.py'

# environments.yml is YAML: read the few values we need through Python (PyYAML is in deploy/requirements.txt)
function Get-Cfg([string]$Path) {
    $code = "import sys,yaml; d=yaml.safe_load(open(sys.argv[1]))['environments'][sys.argv[2]]`nfor p in sys.argv[3].split('.'): d=(d or {}).get(p)`nprint(d if d is not None else '')"
    (& $Python -c $code (Join-Path $KitRoot 'config/environments.yml') $Env $Path).Trim()
}
function Get-WbCfg([string]$Field) {
    $code = "import sys; sys.path.insert(0, sys.argv[1] + '/deploy')`nfrom common.kitconfig import load_config, writeback_cfg`nprint(writeback_cfg(load_config(), sys.argv[2]).get(sys.argv[3], ''))"
    (& $Python -c $code $KitRoot $Env $Field).Trim()
}

$DoCtl = $Target -in 'all', 'sqldb_control'
$DoWh  = $Target -in 'all', 'wh_gold'
$DoWb  = ($Target -eq 'sqldb_writeback') -or ($Target -eq 'all' -and (Get-WbCfg 'enabled') -eq 'True')

if ($DoWh) {
    foreach ($v in @((Get-Cfg 'sql.etl_principal_name'), (Get-Cfg 'groups.sql_consumers.name'), (Get-Cfg 'groups.engineers.name'), (Get-Cfg 'deployment_sp.display_name'))) {
        if ([string]::IsNullOrWhiteSpace($v) -or $v.StartsWith('<')) { throw "config/environments.yml still has a placeholder or empty value ($v) for $Env - fill it first" }
    }
}

if (-not $SkipBuild) {
    Write-Host '== dotnet build (Microsoft.Build.Sql) =='
    if ($DoWh) {
        dotnet build (Join-Path $KitRoot 'src/wh-gold/wh_gold.sqlproj') -c Release
        if ($LASTEXITCODE) { throw 'wh_gold build failed' }
    }
    if ($DoCtl) {
        dotnet build (Join-Path $KitRoot 'src/control-db/sqldb_control.sqlproj') -c Release
        if ($LASTEXITCODE) { throw 'sqldb_control build failed' }
    }
    if ($DoWb) {
        dotnet build (Join-Path $KitRoot 'src/writeback-db/sqldb_writeback.sqlproj') -c Release
        if ($LASTEXITCODE) { throw 'sqldb_writeback build failed' }
    }
}
$WhDacpac  = Join-Path $KitRoot 'src/wh-gold/bin/Release/wh_gold.dacpac'
$CtlDacpac = Join-Path $KitRoot 'src/control-db/bin/Release/sqldb_control.dacpac'
$WbDacpac  = Join-Path $KitRoot 'src/writeback-db/bin/Release/sqldb_writeback.dacpac'

Write-Host '== Entra access token for SQL =='
$Token = (az account get-access-token --resource https://database.windows.net/ --query accessToken -o tsv)
if (-not $Token) { throw 'Could not get an access token (az login / OIDC login first)' }

function Publish-Dacpac([string]$Dacpac, [string]$Server, [string]$Db, [string[]]$Extra = @()) {
    Write-Host "== SqlPackage publish $(Split-Path $Dacpac -Leaf) -> $Db @ $Server =="
    $spArgs = @('/Action:Publish', "/SourceFile:$Dacpac", "/TargetServerName:$Server", "/TargetDatabaseName:$Db",
              "/AccessToken:$Token", '/p:BlockOnPossibleDataLoss=True', '/p:DropObjectsNotInSource=False',
              '/p:IgnorePermissions=True', '/p:IgnoreRoleMembership=True', '/p:ScriptDatabaseOptions=False') + $Extra
    & sqlpackage @spArgs
    if ($LASTEXITCODE) { throw "SqlPackage publish failed for $Db" }
}

if ($DoCtl) {
    Publish-Dacpac $CtlDacpac $r.items.sqldb_control.server $r.items.sqldb_control.database
    if (-not $SkipSeed) {
        & $Python $RunSql --env $Env --target sqldb_control --file 'src/control-db/seed/control_seed_fuel.sql'
        if ($LASTEXITCODE) { throw 'control seed failed' }
    }
}
if ($DoWh) {
    Publish-Dacpac $WhDacpac $r.items.wh_gold.server $r.items.wh_gold.database @(
        "/v:EtlPrincipalName=$(Get-Cfg 'sql.etl_principal_name')",
        "/v:SqlConsumersGroup=$(Get-Cfg 'groups.sql_consumers.name')",
        "/v:EngineersGroup=$(Get-Cfg 'groups.engineers.name')",
        "/v:RlsBypassGroup=$(Get-Cfg 'groups.engineers.name')",
        "/v:DeploySpName=$(Get-Cfg 'deployment_sp.display_name')")
    if ($SeedSecurity) {
        & $Python $RunSql --env $Env --target wh_gold --file 'src/wh-gold/seed/seed_security_demo.sql' `
            --var "TestUserA=$(Get-Cfg 'sql.test_user_a')" --var "TestUserB=$(Get-Cfg 'sql.test_user_b')"
        if ($LASTEXITCODE) { throw 'security seed failed' }
    }
}
if ($DoWb) {
    $endpoint = (& $Python $RunSql --env $Env --target sqldb_writeback --print-endpoint).Trim()
    if ($LASTEXITCODE) { throw 'writeback endpoint unknown (see environments.<ENV>.writeback)' }
    $WbKind, $WbServer, $WbDb = $endpoint.Split('|')
    $extra = @()
    if ($WbKind -ne 'fabric_sqldb') { $extra += '/p:AllowIncompatiblePlatform=True' }   # same dacpac on Azure SQL Hyperscale
    Write-Host "== writeback target: $WbKind =="
    Publish-Dacpac $WbDacpac $WbServer $WbDb $extra

    if (-not $SkipWritebackGrants) {
        $appId = "$($r.workspaces.ingestion_engine.identity.applicationId)"
        $mode = $env:WB_CREATE_USER_MODE
        if (-not $mode) {
            # WITH SID needs no directory lookup and works for users and service principals (Dec 1 2026: FROM EXTERNAL
            # PROVIDER failed for a user without Directory Readers). external_provider only when the app id is unknown.
            $mode = if ($appId) { 'sid' } else { 'external_provider' }
        }
        Write-Host "== writeback grants for $(Get-WbCfg 'identity_name') (CreateUserMode=$mode) =="
        & $Python $RunSql --env $Env --target sqldb_writeback --file 'src/writeback-db/post-deploy/grant_writeback_identity.sql' `
            --var "IdentityName=$(Get-WbCfg 'identity_name')" --var "IdentityAppId=$appId" --var "CreateUserMode=$mode" `
            --var "ExtraPrincipalName=$(Get-WbCfg 'extra_principal_name')"
        if ($LASTEXITCODE) { throw 'writeback grants failed' }
    }
}
Write-Host "== deploy_sql done ($Env) =="
