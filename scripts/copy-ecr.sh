#!/usr/bin/env bash
# Copies the images that run NOW in one AWS account (every ECS service of the cluster, plus the mail Lambda) into the
# ECR repositories of another account, under the same tag AND under the bootstrap tag the first `terragrunt apply` of
# the new account points its task definitions and Lambda at (services `<service>-bootstrap`, gateway `bootstrap`,
# mail `bootstrap`; see bootstrap_image_tag in terraform/variables.tf). So the new stack starts on the code that is in
# production, without a rebuild.
#
#   scripts/copy-ecr.sh            # copies
#   DRY_RUN=1 scripts/copy-ecr.sh  # only lists what it would copy
#
# The destination repositories must exist (the ECR module of the new environment creates them: run
# `terragrunt apply -target=module.pbl_api_ecr -target=module.gateway_ecr -target=module.pbl_mail_service_ecr` first).
# Needs skopeo (copies every platform of a manifest, byte for byte; nothing is pulled into the local docker).
# SRC_PROFILE/SRC_REGION and DST_PROFILE/DST_REGION default to the original account and the Sydney one; CLUSTER to pbl.
set -euo pipefail

SRC_PROFILE=${SRC_PROFILE:-pbl-prod}; SRC_REGION=${SRC_REGION:-ap-southeast-1}
DST_PROFILE=${DST_PROFILE:-pbl-production}; DST_REGION=${DST_REGION:-ap-southeast-2}
CLUSTER=${CLUSTER:-pbl}
MAIL_FUNCTION=${MAIL_FUNCTION:-pbl-mail-service}
command -v skopeo >/dev/null || { echo "skopeo is required" >&2; exit 1; }

src() { aws --profile "$SRC_PROFILE" --region "$SRC_REGION" "$@"; }
dst() { aws --profile "$DST_PROFILE" --region "$DST_REGION" "$@"; }
SRC_ACCOUNT=$(src sts get-caller-identity --query Account --output text)
DST_ACCOUNT=$(dst sts get-caller-identity --query Account --output text)
[[ $SRC_ACCOUNT != "$DST_ACCOUNT" ]] || { echo "source and destination are the same account" >&2; exit 1; }
SRC_REG="$SRC_ACCOUNT.dkr.ecr.$SRC_REGION.amazonaws.com"
DST_REG="$DST_ACCOUNT.dkr.ecr.$DST_REGION.amazonaws.com"
echo "from $SRC_REG to $DST_REG (cluster $CLUSTER)"

AUTH=$(mktemp) # registry logins, kept out of the command lines and deleted on exit
trap 'rm -f "$AUTH"' EXIT
if [[ ${DRY_RUN:-0} != 1 ]]; then
  src ecr get-login-password | skopeo login --authfile "$AUTH" --username AWS --password-stdin "$SRC_REG" >/dev/null
  dst ecr get-login-password | skopeo login --authfile "$AUTH" --username AWS --password-stdin "$DST_REG" >/dev/null
fi

copy() { # copy <repository> <source tag> <destination tag...>
  local repo=$1 from=$2 t
  shift 2
  for t in "$@"; do
    echo "  $repo:$from -> $repo:$t"
    [[ ${DRY_RUN:-0} == 1 ]] || skopeo copy --all --authfile "$AUTH" "docker://$SRC_REG/$repo:$from" "docker://$DST_REG/$repo:$t"
  done
}

mapfile -t SERVICES < <(src ecs list-services --cluster "$CLUSTER" --query 'serviceArns[]' --output text | tr '\t' '\n' | sed 's|.*/||' | sort)
[[ ${#SERVICES[@]} -gt 0 ]] || { echo "no ECS services in cluster $CLUSTER" >&2; exit 1; }
for s in "${SERVICES[@]}"; do
  td=$(src ecs describe-services --cluster "$CLUSTER" --services "$s" --query 'services[0].taskDefinition' --output text)
  image=$(src ecs describe-task-definition --task-definition "$td" --query 'taskDefinition.containerDefinitions[0].image' --output text)
  repo=${image#"$SRC_REG"/}; tag=${repo##*:}; repo=${repo%:*}
  [[ $image == "$SRC_REG/"* ]] || { echo "$s runs $image, not an image of $SRC_REG" >&2; exit 1; }
  if [[ $s == gateway ]]; then copy "$repo" "$tag" "$tag" bootstrap; else copy "$repo" "$tag" "$tag" "$s-bootstrap"; fi
done

image=$(src lambda get-function --function-name "$MAIL_FUNCTION" --query 'Code.ImageUri' --output text)
repo=${image#"$SRC_REG"/}; tag=${repo##*:}; repo=${repo%:*}
copy "$repo" "$tag" "$tag" bootstrap
echo "done"
