#!/usr/bin/env bash
# =============================================================================
# Build the SQL projects (dacpac) and publish them with SqlPackage using an Entra
# access token, then run the seed / grant scripts. Illustrative - validate in DEV first.
#
#   deploy/sql/deploy_sql.sh DEV                            # build + publish all + seed control db (+ writeback if enabled)
#   deploy/sql/deploy_sql.sh QA --skip-build                # CI: dacpacs already built (artifact)
#   deploy/sql/deploy_sql.sh DEV --target wh_gold           # only the warehouse
#   deploy/sql/deploy_sql.sh DEV --target sqldb_writeback   # only the writeback database (Fabric SQL db or Azure SQL)
#   deploy/sql/deploy_sql.sh DEV --seed-security            # also load demo entitlements (test users)
#
# Writeback (environments.<ENV>.writeback): ONE dacpac, two targets. target_kind fabric_sqldb publishes as is;
# azure_sql adds /p:AllowIncompatiblePlatform=True (the dacpac targets SQL database in Fabric). Then
# src/writeback-db/post-deploy/grant_writeback_identity.sql creates the INGESTION-ENGINE workspace identity user:
# FROM EXTERNAL PROVIDER when you are signed in as a user, WITH SID (application id) when signed in as a service
# principal; default WITH SID when the identity app id is resolved (override: WB_CREATE_USER_MODE=external_provider|sid). Skip with --skip-writeback-grants.
#
# Prereqs: .NET 8 SDK, SqlPackage (dotnet tool install -g microsoft.sqlpackage),
#          Azure CLI logged in as the deployment service principal (or OIDC in CI),
#          Python 3.11 + deploy/requirements.txt, ODBC Driver 18, config/resolved.<ENV>.json.
# =============================================================================
set -euo pipefail

ENV_NAME="${1:?usage: deploy_sql.sh <DEV|QA|PROD> [--skip-build] [--skip-seed] [--seed-security] [--skip-writeback-grants] [--target wh_gold|sqldb_control|sqldb_writeback|all]}"
shift || true
SKIP_BUILD=0; SKIP_SEED=0; SEED_SECURITY=0; SKIP_WB_GRANTS=0; TARGET=all
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-build) SKIP_BUILD=1 ;;
    --skip-seed) SKIP_SEED=1 ;;
    --seed-security) SEED_SECURITY=1 ;;
    --skip-writeback-grants) SKIP_WB_GRANTS=1 ;;
    --target) TARGET="$2"; shift ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
case "$TARGET" in all|wh_gold|sqldb_control|sqldb_writeback) ;; *) echo "invalid --target $TARGET" >&2; exit 2 ;; esac

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RESOLVED="$KIT_ROOT/config/resolved.${ENV_NAME}.json"
[[ -f "$RESOLVED" ]] || { echo "Missing $RESOLVED - run deploy/bootstrap/bootstrap_fabric.py --env $ENV_NAME first" >&2; exit 1; }
PY="${PYTHON:-python3}"

json() { "$PY" - "$RESOLVED" "$1" <<'PYEOF'
import json, sys
doc = json.load(open(sys.argv[1]))
cur = doc
for part in sys.argv[2].split("."):
    cur = (cur or {}).get(part)
print(cur if cur is not None else "")
PYEOF
}
cfg() { "$PY" - "$KIT_ROOT/config/environments.yml" "$ENV_NAME" "$1" <<'PYEOF'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
cur = doc["environments"][sys.argv[2]]
for part in sys.argv[3].split("."):
    cur = (cur or {}).get(part)
print(cur if cur is not None else "")
PYEOF
}
wbcfg() { "$PY" - "$KIT_ROOT" "$ENV_NAME" "$1" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1] + "/deploy")
from common.kitconfig import load_config, writeback_cfg
print(writeback_cfg(load_config(), sys.argv[2]).get(sys.argv[3], ""))
PYEOF
}

DO_CTL=0; DO_WH=0; DO_WB=0
[[ "$TARGET" == "all" || "$TARGET" == "sqldb_control" ]] && DO_CTL=1
[[ "$TARGET" == "all" || "$TARGET" == "wh_gold" ]] && DO_WH=1
if [[ "$TARGET" == "sqldb_writeback" ]]; then
  DO_WB=1
elif [[ "$TARGET" == "all" && "$(wbcfg enabled)" == "True" ]]; then
  DO_WB=1
fi

if [[ $DO_WH -eq 1 ]]; then
  ETL_PRINCIPAL="$(cfg sql.etl_principal_name)"
  SQL_CONSUMERS="$(cfg groups.sql_consumers.name)"
  ENGINEERS="$(cfg groups.engineers.name)"
  DEPLOY_SP_NAME="$(cfg deployment_sp.display_name)"
  for v in "$ETL_PRINCIPAL" "$SQL_CONSUMERS" "$ENGINEERS" "$DEPLOY_SP_NAME"; do
    if [[ -z "$v" || "$v" == \<* ]]; then
      echo "config/environments.yml still has a placeholder or empty value ($v) for $ENV_NAME - fill it first" >&2; exit 1
    fi
  done
fi

if [[ $SKIP_BUILD -eq 0 ]]; then
  echo "== dotnet build (Microsoft.Build.Sql) =="
  [[ $DO_WH -eq 1 ]] && dotnet build "$KIT_ROOT/src/wh-gold/wh_gold.sqlproj" -c Release
  [[ $DO_CTL -eq 1 ]] && dotnet build "$KIT_ROOT/src/control-db/sqldb_control.sqlproj" -c Release
  [[ $DO_WB -eq 1 ]] && dotnet build "$KIT_ROOT/src/writeback-db/sqldb_writeback.sqlproj" -c Release
fi
WH_DACPAC="$KIT_ROOT/src/wh-gold/bin/Release/wh_gold.dacpac"
CTL_DACPAC="$KIT_ROOT/src/control-db/bin/Release/sqldb_control.dacpac"
WB_DACPAC="$KIT_ROOT/src/writeback-db/bin/Release/sqldb_writeback.dacpac"

echo "== Entra access token for SQL (audience https://database.windows.net/) =="
TOKEN="$(az account get-access-token --resource https://database.windows.net/ --query accessToken -o tsv)"

publish() { # $1 dacpac  $2 server  $3 database  $4.. extra args
  local dacpac="$1" server="$2" db="$3"; shift 3
  echo "== SqlPackage publish $(basename "$dacpac") -> $db @ $server =="
  sqlpackage /Action:Publish \
    /SourceFile:"$dacpac" \
    /TargetServerName:"$server" \
    /TargetDatabaseName:"$db" \
    /AccessToken:"$TOKEN" \
    /p:BlockOnPossibleDataLoss=True \
    /p:DropObjectsNotInSource=False \
    /p:IgnorePermissions=True \
    /p:IgnoreRoleMembership=True \
    /p:ScriptDatabaseOptions=False \
    "$@"
}

if [[ $DO_CTL -eq 1 ]]; then
  CTL_SERVER="$(json items.sqldb_control.server)"; CTL_DB="$(json items.sqldb_control.database)"
  publish "$CTL_DACPAC" "$CTL_SERVER" "$CTL_DB"
  if [[ $SKIP_SEED -eq 0 ]]; then
    "$PY" "$KIT_ROOT/deploy/sql/run_sql.py" --env "$ENV_NAME" --target sqldb_control \
      --file src/control-db/seed/control_seed_fuel.sql
  fi
fi

if [[ $DO_WH -eq 1 ]]; then
  WH_SERVER="$(json items.wh_gold.server)"; WH_DB="$(json items.wh_gold.database)"
  publish "$WH_DACPAC" "$WH_SERVER" "$WH_DB" \
    /v:EtlPrincipalName="$ETL_PRINCIPAL" \
    /v:SqlConsumersGroup="$SQL_CONSUMERS" \
    /v:EngineersGroup="$ENGINEERS" \
    /v:RlsBypassGroup="$ENGINEERS" \
    /v:DeploySpName="$DEPLOY_SP_NAME"
  if [[ $SEED_SECURITY -eq 1 ]]; then
    "$PY" "$KIT_ROOT/deploy/sql/run_sql.py" --env "$ENV_NAME" --target wh_gold \
      --file src/wh-gold/seed/seed_security_demo.sql \
      --var TestUserA="$(cfg sql.test_user_a)" --var TestUserB="$(cfg sql.test_user_b)"
  fi
fi

if [[ $DO_WB -eq 1 ]]; then
  IFS='|' read -r WB_KIND WB_SERVER WB_DB <<< "$("$PY" "$KIT_ROOT/deploy/sql/run_sql.py" --env "$ENV_NAME" --target sqldb_writeback --print-endpoint)"
  WB_EXTRA=()
  if [[ "$WB_KIND" != "fabric_sqldb" ]]; then
    WB_EXTRA+=("/p:AllowIncompatiblePlatform=True")   # same dacpac (DSP = SQL database in Fabric) on Azure SQL Hyperscale
  fi
  echo "== writeback target: $WB_KIND =="
  publish "$WB_DACPAC" "$WB_SERVER" "$WB_DB" ${WB_EXTRA[@]+"${WB_EXTRA[@]}"}

  if [[ $SKIP_WB_GRANTS -eq 0 ]]; then
    WB_IDENTITY="$(wbcfg identity_name)"
    WB_APP_ID="$(json workspaces.ingestion_engine.identity.applicationId)"
    MODE="${WB_CREATE_USER_MODE:-}"
    if [[ -z "$MODE" ]]; then
      # WITH SID needs no directory lookup (users and service principals); external_provider only without the app id
      if [[ -n "$WB_APP_ID" && "$WB_APP_ID" != "null" ]]; then MODE=sid; else MODE=external_provider; fi
    fi
    echo "== writeback grants for $WB_IDENTITY (CreateUserMode=$MODE) =="
    "$PY" "$KIT_ROOT/deploy/sql/run_sql.py" --env "$ENV_NAME" --target sqldb_writeback \
      --file src/writeback-db/post-deploy/grant_writeback_identity.sql \
      --var IdentityName="$WB_IDENTITY" --var IdentityAppId="$WB_APP_ID" --var CreateUserMode="$MODE" \
      --var ExtraPrincipalName="$(wbcfg extra_principal_name)"
  fi
fi
echo "== deploy_sql done ($ENV_NAME) =="
