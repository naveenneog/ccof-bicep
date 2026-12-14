# 0044: Function package publishing when the App Service token is refused

Status: Accepted after scoped deployment acceptance and full regression, 2026-12-14.

## Context

Cloud Shell can obtain an Azure Resource Manager token, but the customer's Conditional Access
policy refuses the `https://appservice.azure.com` token requested by `config-zip` (AADSTS53003).
Enabling public access does not address token issuance. No additional Entra grants or basic-auth
credentials are available. Stage 7, DR Code and later updates need the same package publisher.

## Decision

Keep the existing Azure CLI `config-zip` path first. On AADSTS53003 only, use the already authorised
ARM resource token with the app's SCM OneDeploy `/api/publish` endpoint. Read the Repository host
from the app's ARM response. Upload the identical ZIP and poll the returned deployment-specific ID.
No `/latest` fallback is allowed: it can report a different deployment. Reject foreign, non-HTTPS,
credential-bearing and non-deployment polling URLs. HTTP redirects do not carry the bearer token.
An HTTP failure, malformed status, failed deployment or timeout remains a deployment failure.

The shared publisher changes no settings, grants or network policy. Existing SCM connectivity is
still required. The separately approved caller-IP SCM window retains its snapshot/finally/readback
behaviour. Neither the publisher nor that window suppresses a Conditional Access policy.

## Alternatives

- Full public access does not fix a refused token and is not required.
- Basic-auth publishing credentials would add another credential path and are not introduced.
- Running from an approved workstation/private runner remains supported.
- An automatic retry of every CLI error could republish after an unrelated failure; it is not used.

## Evidence and limits

The preceding implementation (`e89aa6d`) published successfully on the InfySim Flex resolver with
ARM authentication (deployment recorded in the private rehearsal evidence). That test simulated the CLI
token refusal, not the customer's Conditional Access policy. This packet adds shared updater
coverage, deployment-identity checks and full resume/regression evidence in `docs/STATUS.md`.
No customer resources or Conditional Access policies are changed by the acceptance rehearsal.
The actual Stage 8 allowed request is separately blocked by the current lab pilot's entitlement
response; publishing and host verification do not establish positive runtime acceptance.

References: [Kudu publish API with an Entra bearer token](https://learn.microsoft.com/azure/app-service/deploy-zip#deploy-without-zip-deploy-ui-in-kudu),
[Flex Consumption deployment](https://learn.microsoft.com/azure/azure-functions/flex-consumption-plan#deployment).
