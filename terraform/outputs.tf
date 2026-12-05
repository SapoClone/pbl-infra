output "gateway_url" {
  description = "Public entry point of the backend (the gateway); the ALB DNS name, before the api.* CNAME exists."
  value       = "https://${module.cluster.alb_dns_name}"
}

output "pbl_api_ecr_url" {
  description = "Full repository URL of the shared service repository, for reference."
  value       = module.pbl_api_ecr.url
}

output "github_actions_variables" {
  description = "Repository variables for pbl-api (Settings > Secrets and variables > Actions > Variables). Setting AWS_DEPLOYER_ROLE_ARN switches the deploy jobs on. Print with: terragrunt output -raw github_actions_variables"
  value       = <<-EOT
    AWS_DEPLOYER_ROLE_ARN         = ${module.pbl_api_deployer.role_arn}
    AWS_REGION                    = ${var.aws_region}
    AWS_ECR_REPOSITORY            = ${module.pbl_api_ecr.name}
    AWS_GATEWAY_ECR_REPOSITORY    = ${module.gateway_ecr.name}
    AWS_ECS_CLUSTER               = ${module.cluster.cluster_name}
    GATEWAY_JWKS_URL              = ${local.jwks_url}
    GATEWAY_CORS_ORIGINS          = https://${var.web_subdomain}.${var.domain_name}
  EOT
}

output "pbl_mail_service_ecr_url" {
  description = "Full repository URL (registry + name) — for reference, not what deploy.yml's AWS_ECR_REPOSITORY variable wants."
  value       = module.pbl_mail_service_ecr.url
}

output "pbl_mail_service_ecr_name" {
  description = "Bare repository name. Set as the AWS_ECR_REPOSITORY repo variable in pbl-mail-service — same reasoning as pbl_api_ecr_name."
  value       = module.pbl_mail_service_ecr.name
}

output "email_verification_queue_url" {
  value = module.email_verification_queue.url
}

output "pbl_api_deployer_role_arn" {
  description = "Set as the AWS_DEPLOYER_ROLE_ARN repo variable in pbl-api."
  value       = module.pbl_api_deployer.role_arn
}

output "pbl_mail_service_deployer_role_arn" {
  description = "Set as the AWS_DEPLOYER_ROLE_ARN repo variable in pbl-mail-service."
  value       = module.pbl_mail_service_deployer.role_arn
}

output "ecs_cluster" {
  value = module.cluster.cluster_name
}

output "events_topic_arns" {
  value = module.events.topic_arns
}

output "events_dlq_arns" {
  value = module.events.dlq_arns
}

output "pbl_mail_service_lambda_function_name" {
  value = module.pbl_mail_service.function_name
}

output "pbl_api_https_url" {
  value = "https://api.${var.domain_name}"
}

output "image_bucket_name" {
  value = aws_s3_bucket.images.id
}

output "image_cdn_url" {
  value = "https://${var.cdn_subdomain}.${var.domain_name}"
}

output "acm_regional_validation_cname" {
  description = "Add this as a CNAME record at iNet before the regional ACM cert (api.*) can validate. Print with: terragrunt output -raw acm_regional_validation_cname"
  value       = <<-EOT
    Type:  CNAME
    Host:  ${trimsuffix(tolist(aws_acm_certificate.regional.domain_validation_options)[0].resource_record_name, ".${var.root_domain}.")}
    Value: ${tolist(aws_acm_certificate.regional.domain_validation_options)[0].resource_record_value}
  EOT
}

output "acm_us_east_1_validation_cname" {
  description = "Add this as a CNAME record at iNet before the us-east-1 ACM cert (cdn_subdomain, for CloudFront) can validate. Print with: terragrunt output -raw acm_us_east_1_validation_cname"
  value       = <<-EOT
    Type:  CNAME
    Host:  ${trimsuffix(tolist(aws_acm_certificate.us_east_1.domain_validation_options)[0].resource_record_name, ".${var.root_domain}.")}
    Value: ${tolist(aws_acm_certificate.us_east_1.domain_validation_options)[0].resource_record_value}
  EOT
}

output "pbl_api_cname" {
  description = "Add this as a CNAME record at iNet to make api.sapo.makeasy.id.vn reach the gateway's ALB. Print with: terragrunt output -raw pbl_api_cname"
  value       = <<-EOT
    Type:  CNAME
    Host:  ${trimsuffix("api.${var.domain_name}", ".${var.root_domain}")}
    Value: ${module.cluster.alb_dns_name}
  EOT
}

output "image_cdn_cname" {
  description = "Add this as a CNAME record at iNet to make the image CDN (cdn_subdomain) reach CloudFront. Print with: terragrunt output -raw image_cdn_cname"
  value       = <<-EOT
    Type:  CNAME
    Host:  ${trimsuffix("${var.cdn_subdomain}.${var.domain_name}", ".${var.root_domain}")}
    Value: ${aws_cloudfront_distribution.images.domain_name}
  EOT
}

output "web_url" {
  value = "https://${var.web_subdomain}.${var.domain_name}"
}

output "pbl_web_github_actions_variables" {
  description = "Repository variables for pbl-web (Settings > Secrets and variables > Actions > Variables). Print with: terragrunt output -raw pbl_web_github_actions_variables"
  value       = <<-EOT
    AWS_DEPLOYER_ROLE_ARN = ${module.pbl_web_deployer.role_arn}
    AWS_REGION            = ${var.aws_region}
    WEB_BUCKET            = ${module.web.bucket_name}
    WEB_DISTRIBUTION_ID   = ${module.web.distribution_id}
    VITE_API_URL          = https://api.${var.domain_name}/platform/api/v1
  EOT
}

output "acm_web_validation_cname" {
  description = "Add this as a CNAME record at iNet before the us-east-1 ACM cert for app.* (pbl-web) can validate. Print with: terragrunt output -raw acm_web_validation_cname"
  value       = <<-EOT
    Type:  CNAME
    Host:  ${trimsuffix(tolist(aws_acm_certificate.web.domain_validation_options)[0].resource_record_name, ".${var.root_domain}.")}
    Value: ${tolist(aws_acm_certificate.web.domain_validation_options)[0].resource_record_value}
  EOT
}

output "web_cname" {
  description = "Add this as a CNAME record at iNet to make app.sapo.makeasy.id.vn reach pbl-web. Print with: terragrunt output -raw web_cname"
  value       = <<-EOT
    Type:  CNAME
    Host:  ${trimsuffix("${var.web_subdomain}.${var.domain_name}", ".${var.root_domain}")}
    Value: ${module.web.distribution_domain_name}
  EOT
}
