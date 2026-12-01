#!/usr/bin/env bash
# =============================================================================
# Deploys the Azure SQL Database Hyperscale (serverless) writeback target with the az CLI + Bicep, records the
# endpoint in config/resolved.<ENV>.json (items.sqldb_writeback_azure) and, with --with-schema, publishes the
# SAME dacpac as the Fabric SQL database and the grants. Illustrative - validate in DEV.
#
#   deploy/azure/deploy_writeback_hyperscale.sh DEV --what-if        # preview only
#   deploy/azure/deploy_writeback_hyperscale.sh DEV                  # infrastructure
#   deploy/azure/deploy_writeback_hyperscale.sh DEV --with-schema    # + dacpac + workspace identity user/grants
#
# Reads environments.<ENV>.writeback.azure_sql (subscription, resource group, location, server name, Entra admin
# group, vCores, auto-pause) and kit.tenant_id from config/environments.yml. No secrets: Entra-only authentication.
# Prereqs: Azure CLI (az bicep is installed on demand), Python 3.11 + PyYAML, rights to create resources in the
# subscription. To run --with-schema you must be a member of the Entra admin group (or use a service principal
# that is a member; then the grant script creates the user WITH SID).
# =============================================================================
set -euo pipefail

ENV_NAME="${1:?usage: deploy_writeback_hyperscale.sh <DEV|QA|PROD> [--what-if] [--with-schema]}"
shift || true
WHAT_IF=0; WITH_SCHEMA=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --what-if) WHAT_IF=1 ;;
    --with-schema) WITH_SCHEMA=1 ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_ROOT="$(cd "$HERE/../.." && pwd)"
PY="${PYTHON:-python3}"

az_cfg() { "$PY" - "$KIT_ROOT" "$ENV_NAME" "$1" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1] + "/deploy")
from common.kitconfig import load_config, writeback_cfg
cfg = load_config()
wb = writeback_cfg(cfg, sys.argv[2])
key = sys.argv[3]
if key == "tenant_id":
    print(cfg["kit"].get("tenant_id", ""))
elif key == "target_kind":
    print(wb["target_kind"])
else:
    v = wb["azure_sql"].get(key, "")
    print("" if v is None else v)
PYEOF
}

SUB="$(az_cfg subscription_id)"; RG="$(az_cfg resource_group)"; LOC="$(az_cfg location)"
SERVER="$(az_cfg server_name)"; ADMIN_NAME="$(az_cfg entra_admin_group_name)"; ADMIN_OID="$(az_cfg entra_admin_group_object_id)"
TENANT="$(az_cfg tenant_id)"; MAXV="$(az_cfg max_vcores)"; MINV="$(az_cfg min_vcores)"; PAUSE="$(az_cfg auto_pause_delay_minutes)"
CLIENT_IP="$(az_cfg client_ip)"
MAXV="${MAXV:-2}"; MINV="${MINV:-0.5}"; PAUSE="${PAUSE:--1}"

for pair in "subscription_id=$SUB" "resource_group=$RG" "location=$LOC" "server_name=$SERVER" \
            "entra_admin_group_name=$ADMIN_NAME" "entra_admin_group_object_id=$ADMIN_OID" "kit.tenant_id=$TENANT"; do
  v="${pair#*=}"
  if [[ -z "$v" || "$v" == \<* ]]; then
    echo "environments.$ENV_NAME.writeback.azure_sql: ${pair%%=*} is empty or a placeholder - fill config/environments.yml" >&2; exit 1
  fi
done
if [[ "$PAUSE" != "-1" && "$PAUSE" -lt 60 ]]; then
  echo "auto_pause_delay_minutes must be -1 (off) or >= 60 for Hyperscale serverless (preview)" >&2; exit 1
fi
if [[ "$(az_cfg target_kind)" != "azure_sql" ]]; then
  echo "NOTE: environments.$ENV_NAME.writeback.target_kind is not azure_sql - the notebook/pipeline keep using the Fabric SQL database until you switch it."
fi

az account set --subscription "$SUB"
az group create --name "$RG" --location "$LOC" --tags workload=wheels-fuel-e2e-kit purpose=writeback-demo -o none

PARAMS=(serverName="$SERVER" location="$LOC" databaseName=sqldb_writeback
        entraAdminGroupName="$ADMIN_NAME" entraAdminGroupObjectId="$ADMIN_OID" tenantId="$TENANT"
        maxVcores="$MAXV" minVcores="$MINV" autoPauseDelayMinutes="$PAUSE" clientIpAddress="$CLIENT_IP")
DEPLOYMENT="wb-hyperscale-$(echo "$ENV_NAME" | tr '[:upper:]' '[:lower:]')"

if [[ $WHAT_IF -eq 1 ]]; then
  az deployment group what-if --resource-group "$RG" --name "$DEPLOYMENT" \
    --template-file "$HERE/writeback_hyperscale.bicep" --parameters "${PARAMS[@]}"
  exit 0
fi

echo "== deploying $SERVER/sqldb_writeback (Hyperscale serverless, max $MAXV vCores, min $MINV, auto-pause $PAUSE) =="
OUT="$(az deployment group create --resource-group "$RG" --name "$DEPLOYMENT" \
        --template-file "$HERE/writeback_hyperscale.bicep" --parameters "${PARAMS[@]}" \
        --query properties.outputs -o json)"

"$PY" - "$KIT_ROOT/config/resolved.${ENV_NAME}.json" "$OUT" "$RG" "$ENV_NAME" <<'PYEOF'
import json, pathlib, sys
path, outputs, rg, env = pathlib.Path(sys.argv[1]), json.loads(sys.argv[2]), sys.argv[3], sys.argv[4]
doc = json.loads(path.read_text()) if path.exists() else {"env": env, "workspaces": {}, "items": {}, "warnings": []}
item = {"type": "azureSqlDatabase", "resource_group": rg,
        "server": outputs["serverFqdn"]["value"], "database": outputs["databaseName"]["value"],
        "server_principal_id": outputs["serverPrincipalId"]["value"], "auto_pause_delay": outputs["autoPauseDelay"]["value"]}
doc.setdefault("items", {})["sqldb_writeback_azure"] = item
path.write_text(json.dumps(doc, indent=2) + "\n")
print(f"recorded items.sqldb_writeback_azure in {path.name}: {item['server']} / {item['database']}")
print("To switch the pipeline default to this target, set in config/environments.yml:")
print(f"  environments.{env}.writeback.target_kind: azure_sql")
print(f"  environments.{env}.writeback.server: \"{item['server']}\"")
print(f"  environments.{env}.writeback.database: \"{item['database']}\"")
print("then: python deploy/cicd/generate_parameter_files.py && python deploy/cicd/deploy_items.py --env " + env)
PYEOF

if [[ $WITH_SCHEMA -eq 1 ]]; then
  if [[ "$(az_cfg target_kind)" != "azure_sql" ]]; then
    echo "--with-schema publishes to the CONFIGURED writeback target; set writeback.target_kind: azure_sql first" >&2; exit 1
  fi
  bash "$KIT_ROOT/deploy/sql/deploy_sql.sh" "$ENV_NAME" --target sqldb_writeback
fi
echo "== done =="
