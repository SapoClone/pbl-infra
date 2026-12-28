# The whole backend: eight services and the gateway on one ECS cluster. Only the gateway sits behind the ALB.
# Services find each other by name through ECS Service Connect (http://sales:3000), the same names as in
# pbl-api's docker-compose.yml and krakend.json, so the production gateway config keeps the local hosts.

locals {
  topology = jsondecode(file("${path.module}/events-topology.json"))

  # Sizes are a starting point (256 CPU = 0.25 vCPU). Watch memory on sales and insight first.
  services = {
    platform    = { cpu = 256, memory = 512 }
    catalog     = { cpu = 256, memory = 512 }
    customer    = { cpu = 256, memory = 512 }
    inventory   = { cpu = 256, memory = 512 }
    sales       = { cpu = 256, memory = 512 }
    finance     = { cpu = 256, memory = 512 }
    integration = { cpu = 256, memory = 512 }
    insight     = { cpu = 256, memory = 512 }
  }

  service_port = 3000
  jwks_url     = "http://platform:${local.service_port}/.well-known/jwks.json"

  # Postgres role and schema of each service: see scripts/neon-bootstrap.sql. Platform's hand-written migrations
  # create their tables in `public` whatever DATABASE_SCHEMA says, so platform runs on `public`.
  database_user = { for name in keys(local.services) : name => "pbl_${name}" }
  database_schema = {
    for name in keys(local.services) : name => (name == "platform" ? null : name)
  }

  common_environment = {
    NODE_ENV                     = "production"
    PORT                         = tostring(local.service_port)
    AWS_REGION                   = var.aws_region
    APP_SWAGGER_ENABLED          = "false"
    DATABASE_HOST                = var.database_host
    DATABASE_PORT                = "5432"
    DATABASE_NAME                = var.database_name
    DATABASE_SSL_ENABLED         = "true"
    DATABASE_REJECT_UNAUTHORIZED = "true"
    DATABASE_MAX_CONNECTIONS     = "10"
    REDIS_HOST                   = var.redis_host
    REDIS_PORT                   = tostring(var.redis_port)
    REDIS_TLS_ENABLED            = "true"
    EVENTS_TRANSPORT             = "sns"
  }

  platform_environment = {
    APP_NAME                            = "platform"
    APP_DEBUG                           = "false"
    API_PREFIX                          = "api"
    APP_FALLBACK_LANGUAGE               = "en"
    APP_LOG_LEVEL                       = "warn"
    APP_LOG_SERVICE                     = "console"
    APP_CORS_ORIGIN                     = "false" # the gateway answers CORS
    APP_SWAGGER_ENABLED                 = "true"
    APP_URL                             = "https://api.${var.domain_name}/platform"
    DATABASE_TYPE                       = "postgres"
    DATABASE_LOGGING                    = "false"
    DATABASE_SYNCHRONIZE                = "false"
    SQS_QUEUE_URL                       = module.email_verification_queue.url
    AWS_S3_BUCKET                       = aws_s3_bucket.images.id
    AWS_S3_REGION                       = var.aws_region
    CDN_URL                             = "https://${var.cdn_subdomain}.${var.domain_name}"
    WEB_APP_URL                         = "https://${var.web_subdomain}.${var.domain_name}"
    AUTH_JWT_TOKEN_EXPIRES_IN           = "15m" # SRS FR-M02-03; pbl-web refreshes on 401
    AUTH_REFRESH_TOKEN_EXPIRES_IN       = "7d"
    AUTH_FORGOT_TOKEN_EXPIRES_IN        = "7d"
    AUTH_CONFIRM_EMAIL_TOKEN_EXPIRES_IN = "1d"
    AUTH_JWT_KEY_ID                     = "prod-1"
    AUTH_JWT_ISSUER                     = "platform"
    AUTH_JWT_AUDIENCE                   = "pbl6"
  }

  service_environment = {
    sales = { INVENTORY_URL = "http://inventory:${local.service_port}" }
    integration = {
      SALES_SERVICE_URL            = "http://sales:${local.service_port}"
      LAZADA_LIVE_ENABLED          = var.lazada_live_enabled ? "true" : "false"
      WOOCOMMERCE_WEBHOOK_BASE_URL = var.woocommerce_webhook_base_url != "" ? var.woocommerce_webhook_base_url : "https://api.${var.domain_name}/integration"
      LAZADA_APP_KEY               = var.lazada_app_key
      LAZADA_REGION                = var.lazada_region
      LAZADA_API_BASE_URL          = var.lazada_api_base_url
      LAZADA_AUTH_URL              = var.lazada_auth_url
      LAZADA_AUTH_API_BASE_URL     = var.lazada_auth_api_base_url
      LAZADA_AUTH_TOKEN_URL        = var.lazada_auth_api_base_url
      LAZADA_CALLBACK_URL          = var.lazada_callback_url != "" ? var.lazada_callback_url : "https://api.${var.domain_name}/api/v1/integrations/lazada/callback"
      LAZADA_FRONTEND_REDIRECT_URL = var.lazada_frontend_redirect_url != "" ? var.lazada_frontend_redirect_url : "https://${var.web_subdomain}.${var.domain_name}/settings/integrations"
    }
    # platform asks these services whether a branch can be deactivated or deleted (pbl-api docs/guides/branch-guard.md);
    # the call carries INTERNAL_S2S_TOKEN, which every task already has
    platform = {
      INVENTORY_SERVICE_URL   = "http://inventory:${local.service_port}"
      SALES_SERVICE_URL       = "http://sales:${local.service_port}"
      INTEGRATION_SERVICE_URL = "http://integration:${local.service_port}"
    }

    # catalog issues presigned PUT URLs for the images bucket and links products to the CloudFront domain
    catalog = {
      UPLOADS_DRIVER          = "s3"
      AWS_S3_BUCKET           = aws_s3_bucket.images.id
      AWS_S3_REGION           = var.aws_region
      UPLOADS_PUBLIC_BASE_URL = "https://${var.cdn_subdomain}.${var.domain_name}"
    }
  }

  # SSM parameter ARNs by env var name
  platform_secret_arns = {
    AUTH_JWT_PRIVATE_KEY      = aws_ssm_parameter.platform["AUTH_JWT_PRIVATE_KEY"].arn
    AUTH_FORGOT_SECRET        = aws_ssm_parameter.platform["AUTH_FORGOT_SECRET"].arn
    AUTH_CONFIRM_EMAIL_SECRET = aws_ssm_parameter.platform["AUTH_CONFIRM_EMAIL_SECRET"].arn
    OBSERVE_APP_KEY           = aws_ssm_parameter.platform["OBSERVE_APP_KEY"].arn
    OBSERVE_APP_SECRET        = aws_ssm_parameter.platform["OBSERVE_APP_SECRET"].arn
    APP_SWAGGER_USER          = aws_ssm_parameter.platform["APP_SWAGGER_USER"].arn
    APP_SWAGGER_PASSWORD      = aws_ssm_parameter.platform["APP_SWAGGER_PASSWORD"].arn
  }

  integration_secret_arns = {
    INTEGRATION_CREDENTIAL_MASTER_KEY = aws_ssm_parameter.integration_master_key.arn
    LAZADA_APP_SECRET                 = aws_ssm_parameter.integration_lazada["LAZADA_APP_SECRET"].arn
    LAZADA_OAUTH_STATE_SECRET         = aws_ssm_parameter.integration_lazada["LAZADA_OAUTH_STATE_SECRET"].arn
  }

  service_secrets = {
    for name in keys(local.services) : name => merge(
      {
        DATABASE_PASSWORD  = aws_ssm_parameter.database[name].arn
        REDIS_PASSWORD     = aws_ssm_parameter.shared["REDIS_PASSWORD"].arn
        INTERNAL_S2S_TOKEN = aws_ssm_parameter.shared["INTERNAL_S2S_TOKEN"].arn
      },
      name == "platform" ? local.platform_secret_arns : {},
      name == "integration" ? local.integration_secret_arns : {},
      name == "insight" ? { for parameter in aws_ssm_parameter.openai_api_key : "OPENAI_API_KEY" => parameter.arn } : {},
    )
  }
}

# --- Cluster, load balancer, namespace -------------------------------------

module "cluster" {
  source = "./modules/ecs_cluster"

  name            = "pbl"
  vpc_id          = data.aws_vpc.default.id
  subnet_ids      = data.aws_subnets.default.ids
  service_port    = local.service_port
  certificate_arn = aws_acm_certificate_validation.regional.certificate_arn
}

# --- Runtime permissions ---------------------------------------------------

data "aws_iam_policy_document" "task" {
  for_each = local.services

  # every service publishes to its own topic
  dynamic "statement" {
    for_each = contains(local.topology.topics, each.key) ? [1] : []
    content {
      sid       = "PublishOwnEvents"
      effect    = "Allow"
      actions   = ["sns:Publish"]
      resources = [module.events.topic_arns[each.key]]
    }
  }

  # and the consumers read their own queue
  dynamic "statement" {
    for_each = contains(keys(local.topology.queues), each.key) ? [1] : []
    content {
      sid    = "ConsumeOwnQueue"
      effect = "Allow"
      actions = [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage",
        "sqs:ChangeMessageVisibility",
        "sqs:GetQueueUrl",
        "sqs:GetQueueAttributes",
      ]
      resources = [module.events.queue_arns[each.key]]
    }
  }

  dynamic "statement" {
    for_each = each.key == "platform" ? [1] : []
    content {
      sid       = "SendVerificationEmail"
      effect    = "Allow"
      actions   = ["sqs:SendMessage"]
      resources = [module.email_verification_queue.arn]
    }
  }

  dynamic "statement" {
    for_each = contains(["platform", "catalog"], each.key) ? [1] : []
    content {
      sid       = "Images"
      effect    = "Allow"
      actions   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
      resources = ["${aws_s3_bucket.images.arn}/*"]
    }
  }

  # Catalog HEADs an object after the upload. Without s3:ListBucket S3 answers 403 instead of 404 for a missing
  # key, so "not uploaded yet" would look like an access error.
  dynamic "statement" {
    for_each = each.key == "catalog" ? [1] : []
    content {
      sid       = "ImagesList"
      effect    = "Allow"
      actions   = ["s3:ListBucket"]
      resources = [aws_s3_bucket.images.arn]
    }
  }
}

# --- Services ---------------------------------------------------------------

module "service" {
  source   = "./modules/ecs_app"
  for_each = local.services

  name               = each.key
  cluster_arn        = module.cluster.cluster_arn
  namespace_arn      = module.cluster.namespace_arn
  subnet_ids         = data.aws_subnets.default.ids
  security_group_ids = [module.cluster.tasks_security_group_id]
  container_port     = local.service_port
  cpu                = each.value.cpu
  memory             = each.value.memory
  ecr_repository_url = module.pbl_api_ecr.url
  image_tag          = "${each.key}-${var.bootstrap_image_tag}"

  health_check_command = "wget -q -O /dev/null http://127.0.0.1:${local.service_port}/health || exit 1"

  environment = merge(
    local.common_environment,
    each.key == "platform" ? local.platform_environment : { AUTH_JWKS_URL = local.jwks_url },
    lookup(local.service_environment, each.key, {}),
    local.database_schema[each.key] == null ? {} : { DATABASE_SCHEMA = local.database_schema[each.key] },
    {
      DATABASE_USERNAME = local.database_user[each.key]
      EVENTS_TOPIC_ARN  = module.events.topic_arns[each.key]
    },
  )
  secrets = local.service_secrets[each.key]

  task_role_policy_json = data.aws_iam_policy_document.task[each.key].json
}

module "gateway" {
  source = "./modules/ecs_app"

  name                = "gateway"
  cluster_arn         = module.cluster.cluster_arn
  namespace_arn       = module.cluster.namespace_arn
  subnet_ids          = data.aws_subnets.default.ids
  security_group_ids  = [module.cluster.tasks_security_group_id]
  container_port      = 8080
  cpu                 = 256
  memory              = 512
  ecr_repository_url  = module.gateway_ecr.url
  image_tag           = var.bootstrap_image_tag
  target_group_arn    = module.cluster.gateway_target_group_arn
  expose_in_namespace = false
  attach_task_policy  = false
}

# --- Event bus ---------------------------------------------------------------

module "events" {
  source = "./modules/events"

  topology    = local.topology
  alert_email = var.alert_email
}
