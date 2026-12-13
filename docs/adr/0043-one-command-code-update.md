# ADR 0043: One-command code update; private apps deploy from inside the VNet

Status: accepted (2026-12-13).

## Context

A code update was many commands: admin, sync and reconciler in each region, plus the resolver. On the
2026-12-11 STG update this went wrong in several ways:

- Zip deploy to private Flex Consumption apps failed with SCM 403 from Cloud Shell outside the VNet.
- Public and SCM access were opened by hand and not restored.
- Rerunning Stage 5 to ship code dropped settings added by hand (`ADMIN_GRAPH_ENABLED`,
  `ADMIN_USER_NAMES_ENABLED`).
- Trigger sync was forgotten, and the wrong commit was checked out.

The customer's environments are in production, so any new path must be opt-in, preview by default and
reversible.

## Options for private apps

1. **Deploy from inside the VNet** (update VM, VNet Cloud Shell, self-hosted runner or agent). OneDeploy
   reaches SCM through the private endpoint, and no setting changes. Microsoft Learn: push deployment to a
   secured app needs network and DNS access to the private endpoint
   ([deployment technologies](https://learn.microsoft.com/azure/azure-functions/functions-deployment-technologies#secured-virtual-networks)).
2. **Upload to the Flex deployment storage container.** Rejected. Uploading the package does not deploy it;
   publishing goes through OneDeploy on the SCM endpoint
   ([zip push](https://learn.microsoft.com/azure/azure-functions/deployment-zip-push)), and the storage
   account is private too.
3. **Open public or SCM access temporarily.** It changes the network posture, so it is kept only as an
   opt-in fallback (`-TemporaryPublicAccess`):
   - Open to the caller IP only, one app at a time.
   - Snapshot the settings to evidence, then restore the exact original in `finally` and read it back
     (exit 3 on mismatch).

## Decision

- `Build-CcofRelease.ps1` builds every package once per clean commit, with a manifest.
- `Update-Ccof.ps1` deploys that release using option 1 by default (`-Access Private`), or directly for
  public apps.
- It never runs a stage. It never writes an app setting, and proves this by comparing setting hashes before
  and after. Region B fences must be `true`.
- CI/CD gets an opt-in update run behind an approval. The default pipeline is unchanged.

## Consequences

- Private updates need a machine in the VNet, the same requirement as Stages 6-7.
- Rollback history is per release folder. In CI/CD, roll back by rerunning the update on the earlier commit.
- Restoring a null `scmIpSecurityRestrictionsDefaultAction` writes the effective value (`Allow`), because
  ARM does not accept null. This is functionally identical but shows up in a diff.
