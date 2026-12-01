include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_terragrunt_dir()}/../../terraform"

  # secrets.tfvars is gitignored and lives next to this file — Terragrunt
  # doesn't copy files it doesn't know about into its working directory,
  # so it's passed in explicitly by absolute path rather than relying on
  # Terraform's usual auto-loaded *.auto.tfvars convention.
  extra_arguments "secrets" {
    commands  = get_terraform_commands_that_need_vars()
    arguments = ["-var-file=${get_terragrunt_dir()}/secrets.tfvars"]
  }
}

inputs = {
  # The previous AWS account still holds the CloudFront aliases static.* and app.* (409 CNAMEAlreadyExists), so the
  # new one serves the CDN and the web app under other labels. api.* is an ALB and moves as it is.
  cdn_subdomain = "cdn"
  web_subdomain = "web"

  github_owner        = "SapoClone"
  domain_name         = "sapo.makeasy.id.vn"
  lazada_callback_url = "https://api.sapo.makeasy.id.vn/api/v1/integrations/lazada/callback"
}
