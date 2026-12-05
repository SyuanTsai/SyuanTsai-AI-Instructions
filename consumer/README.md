# Consumer Central Lock

The protected source workflow selects its authority using the base repository's immutable GitHub ID and the central repository's protected main. The central Lock remains the sole tool selector. Catalog sources and installed Skill projections retain their existing digest bindings.

Repository visibility is ignored for admission. Trust requires verified consumer and central repository IDs, protected `main` on both repositories, and the trusted event and workflow context. For `pull_request_target`, the reader checks that the event payload identifies the consumer repository as the head repository before making any authenticated GitHub API call. The live PR must pass the same head repository identity check. The workflow excludes fork PRs and PRs with a missing head repository from jobs that use protected environments, keeping their secrets and Checks App write access unavailable to those PRs.

## Set up a consumer

1. Verify the central and consumer GitHub repository IDs and protected main rules through the approved read-only integration. Record the centrally approved publisher App ID and its exact required-check binding.
2. In a protected adoption change, project the byte-exact reader from [consumer/bootstrap/central_lock.py](bootstrap/central_lock.py) to scripts/central_lock.py and the workflow from [consumer/workflows/central-lock.yml](workflows/central-lock.yml) to .github/workflows/central-lock.yml. Start the repository binding with [the numeric-ID example](examples/central-lock-binding.json), replace all three example values, and install it at config/central-lock-binding.json. Retain config/consumer-gate.json and its repository checks.
3. Configure CENTRAL_LOCK_READ_TOKEN in central-lock-read and consumer-gate so both the verifier and the reporter can reread the protected central snapshot. Supply CONSUMER_GATE_APP_PRIVATE_KEY only in consumer-gate. Set CONSUMER_GATE_APP_ID in both environments to the approved Checks App. Restrict which refs can enter each Environment and keep all credentials out of the three platform jobs. Verify controller lineage, native rules and execution isolation before permitting a successful report.
4. Use the protected central reader's **probe** command with a trusted binding file, the consumer slug, the expected current central commit and the approved publisher App ID. The command requires CENTRAL_LOCK_READ_TOKEN and CENTRAL_LOCK_CONSUMER_TOKEN with read-only scopes. It verifies live GitHub identities, current protected main, the entire Lock, ancestry and admission. It emits selection and admission evidence without a tool archive or check publishing.
5. For an approved migration, validate exact PR and push tuples, the three native platform legs, and the existing repository-contract, skill-validator and skill-tools checks from the approved App. Confirm reporter reauthorization after the Environment wait and the native merge-time admission control. Installations and cutover require their own approvals and platform readback.

For runner preflight, project the existing `.github/actions/runner-prerequisites/action.yml` and its `scripts/ci/` support files from the same reviewed central revision into the consumer's protected controller tree. Preserve their relative paths. The Central Lock template invokes the projected action from `controller`, after the pinned language setup steps and before the gate. Hosted-runner behavior remains available during the projection rollout.

The Central Lock platform job restores the source-tool content cache. Only a successful protected-main push publishes it. The resolver still checks current registry metadata and revalidates cached content before use.

Run the read-only probe from the protected central checkout using Python 3.12 or later.

```text
python -I consumer/bootstrap/central_lock.py probe evidence --binding <trusted-binding.json> --consumer <org/repo> --central-revision <protected-main-sha> --publisher-app-id <app-id>
```

## Protected admission records

The admission entrypoint reads `consumer/central-lock-admission.json` only from the same protected Git tree as the Lock. The v1 record binds the exact central repository ID. `policy.designatedApproverId` is the designated approver's GitHub numeric user ID and must be a positive integer. The designated value for this project is `33409286`. C04 requires positive integer `authorId` and `approverId` values. The `approverId` must equal `policy.designatedApproverId`, and the author may be the approver. Both SHA-256 evidence references, `authorityPromotion` and `enforcementBinding`, are required. The policy also records approved consumer IDs, slugs, canonical events and publisher App IDs.

The activation section is either never-activated with null epoch, null Lock revision and no mandatory participants, or active with a positive decimal-string epoch, the exact Lock byte digest and all applicable mandatory participant IDs. The security section enumerates revoked commits, the pause section records global, repository and Skill scope, and qualification binds a commit to the selected tree, tool interface, and the three platform receipt digests. Each section is a protected control input whose digest is bound into the attempt. Any Skill-level pause currently blocks the CI bridge conservatively.

The prepared artifact contains a Git pack with the exact selected ancestor commit, its tree objects and the approved tool blobs. Each platform verifies the pack digest and reconstructs a detached Git checkout with the protected central origin and only the approved paths populated. The Standard runner checks the selected checkout before running the repository checks, validator and tools. A leg succeeds only after the selected tool returns all three required context results. The aggregate verifies all three receipts. The report job rereads the live PR and the protected central snapshot before publishing success. A changed central revision requires a fresh attempt.

## Historical verification

Central transition evidence is available in Git at c68aa38f6f88a0fa2d9bd5e12c5990fbc66660f1. Reproduce a historical source gate with the exact authority commit and its immutable dependencies. The existing formal workflow artifact remains available for the approved transition boundary. The former one-time adoption material is retained through Git history.
