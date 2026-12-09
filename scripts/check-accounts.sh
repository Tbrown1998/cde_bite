#!/usr/bin/env bash
# CDEBite accounts and access check: AWS, GitHub, Docker Hub, SSM secrets, Google Sheets, Slack.
# Prints OK or FAIL per line. Never prints a secret value.
# Needs GOOGLE_SHEET_IDS in .env, then: bash scripts/check-accounts.sh (from the repo root)

GH_USER="Tbrown1998"
DOCKER_ID="tbrown98"            # lowercase Docker Hub username
# The 4 sheet IDs live in the git-ignored .env as GOOGLE_SHEET_IDS (space separated), not in this public file.
SHEET_IDS=$(sed -nE 's/^GOOGLE_SHEET_IDS="?([^"]*)"?$/\1/p' "$(git rev-parse --show-toplevel 2>/dev/null)/.env" 2>/dev/null)
[[ -n "$SHEET_IDS" ]] || echo "  note: GOOGLE_SHEET_IDS not set in .env, the sheets check will fail"
REPO="cde_bite"

ok()   { printf "  %-34s OK    %s\n" "$1" "$2"; }
fail() { printf "  %-34s FAIL  %s\n" "$1" "$2"; }
param() { aws ssm get-parameter --name "$1" --with-decryption --query Parameter.Value --output text 2>/dev/null; }

echo "== AWS session"
if ARN=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null); then
  ok "aws identity" "$ARN"
else
  fail "aws identity" "run: aws sso login"; exit 1
fi

echo "== GitHub"
url=$(git -C ~/cde_bite remote get-url origin 2>/dev/null)
[[ "$url" == "git@github.com:$GH_USER/$REPO.git" ]] && ok "local remote" "$url" || fail "local remote" "${url:-none}"
vis=$(curl -s "https://api.github.com/repos/$GH_USER/$REPO" \
  | python3 -c 'import sys,json; print(json.load(sys.stdin).get("visibility","missing"))' 2>/dev/null)
[[ "$vis" == "public" ]] && ok "repo visibility" "$vis" || fail "repo visibility" "${vis:-missing}"
rules=$(curl -s "https://api.github.com/repos/$GH_USER/$REPO/rules/branches/main" \
  | python3 -c 'import sys,json
d=json.load(sys.stdin)
print(" ".join(sorted(r.get("type","") for r in d)) if isinstance(d,list) else "")' 2>/dev/null)
for r in deletion non_fast_forward pull_request required_linear_history; do
  [[ " $rules " == *" $r "* ]] && ok "main rule: $r" "" || fail "main rule: $r" "not active on main"
done

echo "== Docker Hub"
dh=$(curl -s "https://hub.docker.com/v2/repositories/$DOCKER_ID/$REPO/" \
  | python3 -c 'import sys,json
d=json.load(sys.stdin)
print("missing" if "name" not in d else ("private" if d.get("is_private") else "public"))' 2>/dev/null)
[[ "$dh" == "public" ]] && ok "repo $DOCKER_ID/$REPO" "$dh" || fail "repo $DOCKER_ID/$REPO" "${dh:-missing}"

echo "== SSM parameters"
for p in google/sheets_sa_key slack/alerts_webhook_url bootcamp/aws_access_key_id bootcamp/aws_secret_access_key supabase/credentials; do
  t=$(aws ssm get-parameter --name "/cdebite/shared/$p" --query Parameter.Type --output text 2>/dev/null)
  [[ "$t" == "SecureString" ]] && ok "/cdebite/shared/$p" "$t" || fail "/cdebite/shared/$p" "${t:-missing}"
done

echo "== Google Sheets (as the service account)"
SHEET_IDS="$SHEET_IDS" uv run --quiet --no-project --python 3.12 --with gspread python - <<'PY' || fail "sheets" "see error above"
import json, os, subprocess, gspread
key = subprocess.run(
    ["aws", "ssm", "get-parameter", "--name", "/cdebite/shared/google/sheets_sa_key",
     "--with-decryption", "--query", "Parameter.Value", "--output", "text"],
    capture_output=True, text=True, check=True).stdout
gc = gspread.service_account_from_dict(json.loads(key), scopes=gspread.auth.READONLY_SCOPES)
for sid in os.environ["SHEET_IDS"].split():
    try:
        sh = gc.open_by_key(sid)
        print(f"  {sh.title[:34]:<34} OK    {len(sh.sheet1.get_all_values())} rows")
    except Exception as e:
        print(f"  {sid[:34]:<34} FAIL  {type(e).__name__}")
PY

echo "== Slack"
res=$(curl -s -X POST -H 'Content-type: application/json' \
  --data '{"text":":white_check_mark: CDEBite accounts check ran"}' \
  "$(param /cdebite/shared/slack/alerts_webhook_url)")
[[ "$res" == "ok" ]] && ok "webhook post" "check #cdebite-alerts" || fail "webhook post" "${res:-no response}"

echo "== Bootcamp AWS key"
(
  KEY_ID=$(param /cdebite/shared/bootcamp/aws_access_key_id)
  SECRET=$(param /cdebite/shared/bootcamp/aws_secret_access_key)
  unset AWS_PROFILE
  export AWS_ACCESS_KEY_ID="$KEY_ID" AWS_SECRET_ACCESS_KEY="$SECRET" AWS_DEFAULT_REGION=eu-central-1
  if who=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null); then ok "bootcamp identity" "$who"; else fail "bootcamp identity" "key rejected"; fi
  n=$(aws s3 ls s3://cde-capstone-project/cdebite/ 2>/dev/null | wc -l)
  [[ "$n" -gt 0 ]] && ok "source bucket" "$n top-level entries" || fail "source bucket" "cannot list"
)

echo "== No keys left on disk"
if gitleaks dir ~/cde_bite --no-banner --log-level error >/dev/null 2>&1; then ok "gitleaks ~/cde_bite" "clean"; else fail "gitleaks ~/cde_bite" "run: gitleaks dir ~/cde_bite"; fi
left=$(find ~/.secrets -type f 2>/dev/null | wc -l)
[[ "$left" -eq 0 ]] && ok "$HOME/.secrets" "empty" || fail "$HOME/.secrets" "$left file(s) left, shred them"
