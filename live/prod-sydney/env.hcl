# The new account (profile pbl-production, 799732569531). Its organization's service control policy denies EC2, ECS, ECR
# and S3 everywhere except ap-southeast-2. CloudFront certificates stay in us-east-1 (root.hcl).
locals {
  aws_region = "ap-southeast-2"
}
