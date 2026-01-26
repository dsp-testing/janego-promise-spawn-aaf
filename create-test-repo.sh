#!/bin/bash

# Script to create two testing repos in dsp-testing org
# and push the current repo's main branch to them

set -e

ORG="dsp-testing"
REPO_NAME_1="nickfyson_promise-spawn_classic"
REPO_NAME_2="nickfyson_promise-spawn_agentic"
FULL_REPO_1="${ORG}/${REPO_NAME_1}"
FULL_REPO_2="${ORG}/${REPO_NAME_2}"
CAMPAIGN_NAME="nickfyson_promise-spawn_demo"

# Get existing repo IDs (if they exist)
echo "Getting existing repo IDs (if any)..."
OLD_REPO_ID_1=$(gh api "/repos/${FULL_REPO_1}" --jq '.id' 2>/dev/null || echo "")
OLD_REPO_ID_2=$(gh api "/repos/${FULL_REPO_2}" --jq '.id' 2>/dev/null || echo "")
echo "  Old repo 1 ID: ${OLD_REPO_ID_1:-none}"
echo "  Old repo 2 ID: ${OLD_REPO_ID_2:-none}"

# Function to delete repo and verify it's gone
delete_repo() {
  local FULL_REPO=$1
  local REPO_NAME=$2
  
  echo "[${REPO_NAME}] Deleting existing repo if it exists..."
  gh repo delete "${FULL_REPO}" --yes 2>/dev/null || true
  
  # Verify deletion
  echo "[${REPO_NAME}] Verifying repo is deleted..."
  local MAX_DELETE_ATTEMPTS=10
  local DELETE_ATTEMPT=0
  while [ $DELETE_ATTEMPT -lt $MAX_DELETE_ATTEMPTS ]; do
    DELETE_ATTEMPT=$((DELETE_ATTEMPT + 1))
    if ! gh api "/repos/${FULL_REPO}" --jq '.id' 2>/dev/null; then
      echo "✓ [${REPO_NAME}] Repo confirmed deleted"
      return 0
    fi
    echo "  [${REPO_NAME}] Still exists, waiting 5s (attempt ${DELETE_ATTEMPT}/${MAX_DELETE_ATTEMPTS})..."
    sleep 5
  done
  echo "✗ [${REPO_NAME}] Failed to confirm deletion"
  exit 1
}

# Function to setup a repo (create, push, disable dependabot)
setup_repo() {
  local FULL_REPO=$1
  local REPO_NAME=$2
  
  echo "[${REPO_NAME}] Creating repo..."
  gh repo create "${FULL_REPO}" --public --description "Test repo for promise-spawn"

  echo "[${REPO_NAME}] Pushing main branch..."
  git push --force "https://github.com/${FULL_REPO}.git" main

  echo "[${REPO_NAME}] Disabling Dependabot features..."
  gh api -X PUT "/repos/${FULL_REPO}/vulnerability-alerts" -i 2>/dev/null && \
    gh api -X DELETE "/repos/${FULL_REPO}/vulnerability-alerts" || true
  gh api -X DELETE "/repos/${FULL_REPO}/automated-security-fixes" 2>/dev/null || true

  echo "✓ [${REPO_NAME}] Setup complete"
}

# Delete both repos first
delete_repo "${FULL_REPO_1}" "${REPO_NAME_1}"
delete_repo "${FULL_REPO_2}" "${REPO_NAME_2}"

# Setup both repos
setup_repo "${FULL_REPO_1}" "${REPO_NAME_1}"
setup_repo "${FULL_REPO_2}" "${REPO_NAME_2}"

# Verify new repo IDs are different from old ones
echo "Verifying new repos have different IDs..."
NEW_REPO_ID_1=$(gh api "/repos/${FULL_REPO_1}" --jq '.id')
NEW_REPO_ID_2=$(gh api "/repos/${FULL_REPO_2}" --jq '.id')
echo "  New repo 1 ID: ${NEW_REPO_ID_1}"
echo "  New repo 2 ID: ${NEW_REPO_ID_2}"

if [ -n "$OLD_REPO_ID_1" ] && [ "$OLD_REPO_ID_1" = "$NEW_REPO_ID_1" ]; then
  echo "✗ Repo 1 ID unchanged - deletion may have failed"
  exit 1
fi
if [ -n "$OLD_REPO_ID_2" ] && [ "$OLD_REPO_ID_2" = "$NEW_REPO_ID_2" ]; then
  echo "✗ Repo 2 ID unchanged - deletion may have failed"
  exit 1
fi
echo "✓ Repos confirmed recreated with new IDs"

# Enable CodeQL on both repos in parallel
echo "Enabling CodeQL default setup on both repos in parallel..."
gh api -X PATCH "/repos/${FULL_REPO_1}/code-scanning/default-setup" \
  -f state="configured" \
  -f query_suite="default" &
PID1=$!

gh api -X PATCH "/repos/${FULL_REPO_2}/code-scanning/default-setup" \
  -f state="configured" \
  -f query_suite="default" &
PID2=$!

wait $PID1 $PID2
echo "✓ CodeQL default setup enabled on both repos"

# Prompt user to enable FF for agentic repo
echo ""
echo "=============================================="
echo "ACTION REQUIRED: Enable Feature Flag"
echo "=============================================="
echo ""
echo "Please enable the CCA feature flag for the agentic repo:"
echo ""
echo "  Repo: ${FULL_REPO_2}"
echo ""
echo "  Go to: https://devportal.githubapp.com/feature-flags/code_scanning_autofix_use_cca/targeting-rules/actors-view?stamp=dotcom"
echo ""
echo "Add the repo to the feature flag targeting rules, then return here."
echo ""
read -p "Press Enter when the feature flag is enabled..."
echo ""
echo "✓ Continuing..."

# Wait for alerts on both repos
echo "Waiting for code scanning alerts on both repos..."
MAX_ATTEMPTS=30
ATTEMPT=0
ALERTS_FOUND_1=0
ALERTS_FOUND_2=0

while [ $ATTEMPT -lt $MAX_ATTEMPTS ]; do
  ATTEMPT=$((ATTEMPT + 1))
  
  if [ "$ALERTS_FOUND_1" -eq 0 ]; then
    RESPONSE_1=$(gh api "/repos/${FULL_REPO_1}/code-scanning/alerts?per_page=1" 2>&1) || true
    if echo "$RESPONSE_1" | grep -q '"number"'; then
      ALERTS_FOUND_1=1
      echo "✓ [${REPO_NAME_1}] Found code scanning alerts"
    fi
  fi
  
  if [ "$ALERTS_FOUND_2" -eq 0 ]; then
    RESPONSE_2=$(gh api "/repos/${FULL_REPO_2}/code-scanning/alerts?per_page=1" 2>&1) || true
    if echo "$RESPONSE_2" | grep -q '"number"'; then
      ALERTS_FOUND_2=1
      echo "✓ [${REPO_NAME_2}] Found code scanning alerts"
    fi
  fi
  
  if [ "$ALERTS_FOUND_1" -eq 1 ] && [ "$ALERTS_FOUND_2" -eq 1 ]; then
    echo "✓ Both repos have alerts"
    break
  fi
  
  echo "  Attempt ${ATTEMPT}/${MAX_ATTEMPTS}: Waiting for alerts (repo1: ${ALERTS_FOUND_1}, repo2: ${ALERTS_FOUND_2})..."
  sleep 30
done

if [ "$ALERTS_FOUND_1" -eq 0 ] || [ "$ALERTS_FOUND_2" -eq 0 ]; then
  echo "✗ Not all repos have alerts after ${MAX_ATTEMPTS} attempts, skipping campaign creation"
  exit 1
fi

# Delete existing campaign
echo "Deleting existing campaign '${CAMPAIGN_NAME}' if it exists..."
EXISTING_CAMPAIGN_NUM=$(gh api "/orgs/${ORG}/campaigns" --jq ".[] | select(.name == \"${CAMPAIGN_NAME}\") | .number" 2>/dev/null || echo "")
if [ -n "$EXISTING_CAMPAIGN_NUM" ]; then
  gh api -X DELETE "/orgs/${ORG}/campaigns/${EXISTING_CAMPAIGN_NUM}" 2>/dev/null || true
  echo "  Deleted existing campaign (number: ${EXISTING_CAMPAIGN_NUM})"
fi

# Get alert numbers (repo IDs already fetched earlier)
echo "Getting alert numbers..."
ALERT_NUMBER_1=$(gh api "/repos/${FULL_REPO_1}/code-scanning/alerts?per_page=1" --jq '.[0].number')
ALERT_NUMBER_2=$(gh api "/repos/${FULL_REPO_2}/code-scanning/alerts?per_page=1" --jq '.[0].number')

echo "  Repo 1: ID=${NEW_REPO_ID_1}, Alert=${ALERT_NUMBER_1}"
echo "  Repo 2: ID=${NEW_REPO_ID_2}, Alert=${ALERT_NUMBER_2}"

# Create campaign with alerts from both repos
echo "Creating security campaign '${CAMPAIGN_NAME}'..."
DUE_DATE=$(date -v+30d +%Y-%m-%dT23:59:59Z 2>/dev/null || date -d "+30 days" +%Y-%m-%dT23:59:59Z)

CAMPAIGN_RESPONSE=$(gh api -X POST "/orgs/${ORG}/campaigns" \
  --input - <<EOF
{
  "name": "${CAMPAIGN_NAME}",
  "description": "Security campaign for promise-spawn demo repos",
  "managers": ["nickfyson"],
  "ends_at": "${DUE_DATE}",
  "code_scanning_alerts": [
    {
      "repository_id": ${NEW_REPO_ID_1},
      "alert_numbers": [${ALERT_NUMBER_1}]
    },
    {
      "repository_id": ${NEW_REPO_ID_2},
      "alert_numbers": [${ALERT_NUMBER_2}]
    }
  ]
}
EOF
)

CAMPAIGN_NUMBER=$(echo "$CAMPAIGN_RESPONSE" | jq -r '.number')
echo "✓ Security campaign created"
echo ""
echo "View campaign: https://github.com/orgs/${ORG}/security/campaigns/${CAMPAIGN_NUMBER}"
echo ""

# Wait for autofix on classic repo only (agentic won't have autofix)
echo "Waiting for autofix suggestion on classic repo..."
MAX_AUTOFIX_ATTEMPTS=30
AUTOFIX_ATTEMPT=0
AUTOFIX_FOUND=0

while [ $AUTOFIX_ATTEMPT -lt $MAX_AUTOFIX_ATTEMPTS ]; do
  AUTOFIX_ATTEMPT=$((AUTOFIX_ATTEMPT + 1))
  
  AUTOFIX_RESPONSE=$(gh api "/repos/${FULL_REPO_1}/code-scanning/alerts/${ALERT_NUMBER_1}/autofix" 2>&1) || true
  if echo "$AUTOFIX_RESPONSE" | grep -q '"status".*"success"'; then
    AUTOFIX_FOUND=1
    echo "✓ [${REPO_NAME_1}] Autofix suggestion available"
    break
  fi
  
  echo "  Attempt ${AUTOFIX_ATTEMPT}/${MAX_AUTOFIX_ATTEMPTS}: No autofix yet, waiting 30s..."
  sleep 30
done

if [ "$AUTOFIX_FOUND" -eq 0 ]; then
  echo "✗ No autofix found after ${MAX_AUTOFIX_ATTEMPTS} attempts"
fi

echo ""
echo "View security tabs:"
echo "  https://github.com/${FULL_REPO_1}/security"
echo "  https://github.com/${FULL_REPO_2}/security"
echo ""
echo "View campaign:"
echo "  https://github.com/orgs/${ORG}/security/campaigns/${CAMPAIGN_NUMBER}"
