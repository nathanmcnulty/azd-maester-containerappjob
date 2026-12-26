# Container Apps Job offline package review

This directory prepares two local import checks for Maester 3.0.0. Production
still uses the 2.3.0 lock, commands and job template. Nothing in this directory
can publish an image, update a job or start an assessment. Keep these files
out of deployment inputs. The [pilot](../../docs/maester-300-pilot.md)
separately covers the inner launcher and synthetic reports.

## Repeat the checks

Use a trusted LF checkout, Linux x64, PowerShell 7.6.6 on .NET 10, Python
3.11+, GNU coreutils, tar and util-linux with private user, mount and network
namespaces. Use a fresh offline scratch workspace with no credentials. Set
`TMPDIR`, `TEMP`, `TMP`, HOME and cache paths there. Set `PACKAGES` to an
absolute offline input directory containing each of the nine Gallery archives
in [candidate.lock.json](candidate.lock.json) as `<name>.<version>.nupkg`,
the original `powershell-7.6.6-linux-x64.tar.gz` and, for the stable smoke
test, `Maester.2.3.0.nupkg` from the production lock. Use a new output
directory on the same filesystem as TMPDIR. No downloads occur.

From the repository root, prepare and then independently rebuild against the
expected manifest digest from the reviewed source. Treat the source revision,
toolchain and expected digest as separate trusted inputs. Never run a command
from a supplied manifest.

```bash
tool=review/packaging/New-CajOfflinePackage.ps1
out="$TMPDIR/caj-check"
args=(-EnableMaester300Evidence -CandidateLock review/packaging/candidate.lock.json
      -PackageDirectory "$PACKAGES")
pwsh -NoProfile -NonInteractive -File "$tool" "${args[@]}" -OutputDirectory "$out"
pwsh -NoProfile -NonInteractive -File "$tool" "${args[@]}" -VerifyDirectory "$out" \
  -ExpectedManifestSha256 311eea1f6e9860d7a26f6e4c21ef4d3941d7e5206703f85aea466af88b3271cc
python3 review/packaging/check_paths.py --enable-maester300-evidence --packages "$PACKAGES"
```

Both operations require the explicit switch and the exact lock bytes. The
review lock changes only the Maester version and digest. The builder pins
[source.sha256](source.sha256) for the production inputs at
`87652fc7fb1d7271b935cfd13e4c0b9a6fc33e30`. The verifier compares the
entire file set to a fresh deterministic build. A self-reported hash or an
edited manifest with recomputed hashes cannot substitute for that comparison.

## What runs

Both paths use the repository staging and ZIP functions, installer and
launcher. Generated copies require the exact mode, `-ValidateRuntimeOnly`
and `-EnableMaester300Evidence`, and check the full lock before extraction
by the launcher. The generated runner also enforces both switches and the
lock on direct invocation. It ends at the existing import receipt, before
the live entry point. The harness builds its own fresh packet and checks
the command arrays against the repository before execution.

* **Non-ACR** runs the outer shell embedded by Bicep with `/bin/sh -c`.
  Its generated copy pins the embedded bootstrap and forwards both switches.
  Local file transport checks ZIP size and SHA-256 before the production
  expansion function runs. The stock outer shell passes only the mode.
* **ACR** checks the Docker and job command prefixes and runs the explicit
  `/bin/sh /opt/maester/Start-MaesterContainerJob.sh acr` command with both
  switches. Disposable bind mounts inside a private namespace supply the
  staged layout and verified modules. An image-only update would leave the
  existing job command unchanged. The ACR input ZIP has no image digest.
* **Stable** runs the production runtime-only smoke with the 2.3.0 lock
  and local transport. The stock runner rejects either switch/lock mismatch.

Nine packages are checked and extracted for each candidate path. The default
receipt confirms five imports. Exchange, Teams and tenant workload behavior
remain unqualified. The harness also exercises missing inputs, drifted locks,
rehashed substitutions, invalid handoffs and bootstrap corruption. These
checks add to the registered repository tests and do not replace them.

## Holds

Any future native trial requires a separate reviewed change and owner
authorization. Keep it blocked until the exact tenant, deployment, job,
identity and destination are independently correlated. Require a quiescent
Manual job with no schedule or active executions. Check ownership tags,
registry against deployment output, command, arguments and environment
against the observed template. Reject incompatible values and unresolved
secret references. These tools never contact or validate a live target.

Retain one verified rollback record binding ownership, principal, prior
lock, configuration and command to the original immutable image digest or
storage account, blob, byte length and ZIP hash. Require native candidate
pull or private readback, same-job rollback evidence, destination and
execution correlation, and independent operator validation. The legacy
operator path still needs separate review. No tenant consent, workload,
permission or promotion approval follows from these results. The three
selected deprecated Graph controls remain subject to applicability review.
Conditional skips retain their existing treatment. Draft #70 stays separate.
