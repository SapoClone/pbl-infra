# Moving the stack to another AWS account (original, ap-southeast-1 → new, ap-southeast-2)

The new account (profile `pbl-production`) sits in an AWS Organization whose service control policy denies EC2, ECS,
ECR and S3 outside **ap-southeast-2 (Sydney)**; the stack is therefore rebuilt there, not just re-homed. The domain
(`sapo.makeasy.id.vn`), Neon, Upstash and Resend stay as they are, and `secrets.tfvars` is reused, so passwords, the JWT
key and the service-to-service token do not change (tokens issued before the move stay valid).

The new stack is built **next to** the old one and only the DNS CNAMEs at iNet are switched at the end, so rolling back is
pointing them back. The two environments:

| | `live/prod` | `live/prod-sydney` |
|---|---|---|
| AWS profile | `pbl-prod` (232812966479) | `pbl-production` (799732569531) |
| Region (`env.hcl`) | ap-southeast-1 | ap-southeast-2 |
| State | `pbl-infra-tfstate-232812966479` | `pbl-infra-tfstate-799732569531` (created by Terragrunt on first run) |

CloudFront certificates stay in us-east-1 (`root.hcl`); that region is allowed for ACM.

Latency: the services in Sydney talk to Neon (us-east-2 today) and Upstash. Check response times in step 6; if they are
too slow, move the database to a closer Neon region with `scripts/copy-neon.sh` + `scripts/replace-neon.sh`.

## 1. Build the new stack

```bash
cd live/prod-sydney            # secrets.tfvars is a copy of live/prod's (gitignored)
export AWS_PROFILE=pbl-production
aws sts get-caller-identity    # must say 799732569531
terragrunt apply -target=module.pbl_api_ecr -target=module.gateway_ecr -target=module.pbl_mail_service_ecr
```

Terragrunt asks to create the state bucket and lock table in the new account on the first run: answer yes.

## 2. Copy the running images (no rebuild)

```bash
cd ../..                       # pbl-infra root
DRY_RUN=1 scripts/copy-ecr.sh  # lists what is copied
scripts/copy-ecr.sh            # every running service image + the mail Lambda, also under the bootstrap tags
```

## 3. Apply everything else

```bash
cd live/prod-sydney
terragrunt apply
```

The apply waits on three ACM certificates until their validation CNAMEs exist at iNet. In another terminal:
`terragrunt output acm_regional_validation_cname acm_us_east_1_validation_cname acm_web_validation_cname` and add all
three at iNet. The old account's validation CNAMEs stay (different names), so nothing breaks there.

## 4. Copy the data that is not in Neon

```bash
aws --profile pbl-prod s3 sync s3://pbl-images-232812966479 s3://pbl-images-799732569531 --source-region ap-southeast-1 --region ap-southeast-2
```

(The profiles are separate: if the sync is refused, run it as `aws s3 cp` through a local directory.)
pbl-web's bucket needs nothing: step 5 deploys it.

## 5. Point the GitHub repos at the new account, deploy

In **pbl-api**, **pbl-mail-service** and **pbl-web** (Settings → Secrets and variables → Actions → Variables) set the
values printed by `terragrunt output -raw github_actions_variables` and `pbl_web_github_actions_variables`
(`AWS_DEPLOYER_ROLE_ARN`, `AWS_REGION`, `AWS_ECR_REPOSITORY`, `AWS_ECS_CLUSTER`, `AWS_LAMBDA_FUNCTION_NAME`,
`WEB_BUCKET`, `WEB_DISTRIBUTION_ID`, …). From now on every deploy goes to the new account; the old stack keeps the
version it runs. Run the deploy workflows of the three repos once (pbl-api's migration task finds everything applied).

## 6. Check it before any DNS change

Use the ALB and CloudFront hostnames from the outputs (`gateway_url`, `image_cdn_url`, `web_url`), not the real names:
`curl -H 'Host: api.sapo.makeasy.id.vn' https://<alb-dns>/…` fails the certificate check by design, so use `curl -k` or
the e2e suite (`E2E_GATEWAY_URL`). Look at: login, a POS sale, an image upload and download, a forgot-password email
(Lambda + SQS), the event bus (SNS → SQS, empty DLQs) and response times against Neon.

## 7. Cutover (quiet hour)

1. Pause writers on the old stack: `AWS_PROFILE=pbl-prod scripts/backend.sh stop`; let queues drain.
2. Re-sync S3 (step 4 again) for the last images.
3. In Neon nothing moves: both stacks use the same database.
4. At iNet change the three CNAMEs (`api.sapo`, `static.sapo`, `app.sapo`) to the new ALB / CloudFront names (outputs
   `pbl_api_cname`, `image_cdn_cname`, `web_cname`). Lower their TTL a day before.
5. Check `https://api.sapo.makeasy.id.vn`, `https://app.sapo.makeasy.id.vn`, then run the e2e suite against production.

Rollback: set the CNAMEs back and `AWS_PROFILE=pbl-prod scripts/backend.sh start`.

## 8. Tear down the old account (after a few days)

Keep the old stack stopped (`backend.sh stop`) for a soak period. Then: empty the old image bucket (it is
`force_destroy`-less), `cd live/prod && AWS_PROFILE=pbl-prod terragrunt destroy`, and finally delete the state bucket
`pbl-infra-tfstate-232812966479` and the `pbl-infra-tf-locks` table by hand. The OIDC provider and roles of the old
account go with the destroy, so the GitHub variables must already point at the new account.

## What happened in practice (the old account became unreachable)

- The old account's credentials stopped working (`InvalidClientTokenId`) and its ALB and CloudFront names no longer
  resolve, so it was most likely closed. Anything that needs it is dropped: the image copy (`scripts/copy-ecr.sh`) and the
  S3 sync do not apply; the images are rebuilt from git by the deploy workflows, and the mail Lambda's `bootstrap` image
  is built from pbl-mail-service (`docker buildx build --target production --platform linux/amd64 --provenance=false
  --sbom=false --push -t <ecr>/pbl-mail-service:bootstrap .`). User-uploaded images in the old bucket are gone.
- CloudFront answers `409 CNAMEAlreadyExists` for `static.*` and `app.*` while distributions of the old account hold those
  aliases (an ALB, so `api.*`, is not affected). `live/prod-sydney` therefore serves the CDN and the web app under other
  labels: `cdn_subdomain = "cdn"` and `web_subdomain = "web"` (`cdn.sapo.makeasy.id.vn`, `web.sapo.makeasy.id.vn`). Those
  need their own ACM certificates and validation CNAMEs; `api.*` is unchanged, so are pbl-web's `VITE_API_URL` and the
  Lazada callback. `GATEWAY_CORS_ORIGINS` (pbl-api variable) must become `https://web.sapo.makeasy.id.vn`.
