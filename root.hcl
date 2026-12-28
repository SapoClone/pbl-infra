# Root Terragrunt config — every live/<env>/terragrunt.hcl includes this
# for its backend + provider setup, so both are defined exactly once no
# matter how many environments (currently just prod) end up under live/.

# The region comes from the environment's own env.hcl (live/<env>/env.hcl): prod is the original account in
# ap-southeast-1, prod-sydney is the new account, where an organization policy only allows ap-southeast-2.
locals {
  aws_region = read_terragrunt_config("${get_terragrunt_dir()}/env.hcl").locals.aws_region
}

# S3 backend, with the bucket and DynamoDB lock table created
# automatically on first run if they don't exist yet — this is the actual
# payoff of Terragrunt here: it sidesteps the classic "you need a bucket
# to hold state, but creating that bucket is itself something you'd want
# state for" bootstrap problem that plain Terraform's S3 backend leaves
# to you to solve by hand.
remote_state {
  backend = "s3"

  generate = {
    path      = "backend.tf"
    if_exists = "overwrite_terragrunt"
  }

  config = {
    bucket         = "pbl-infra-tfstate-${get_aws_account_id()}"
    # on Windows the path has backslashes, which would be another, empty state
    key            = "${replace(path_relative_to_include(), "\\", "/")}/terraform.tfstate"
    region         = local.aws_region
    encrypt        = true
    dynamodb_table = "pbl-infra-tf-locks"
  }
}

generate "provider" {
  path      = "provider.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<EOF
provider "aws" {
  region = "${local.aws_region}"
}

# CloudFront's ACM certificate must be requested in us-east-1 no matter
# which region the rest of the stack lives in — this alias exists only
# for that certificate (see terraform/acm.tf).
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}
EOF
}

inputs = {
  aws_region = local.aws_region
}
