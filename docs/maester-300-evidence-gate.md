# Maester 3.0.0 assessment evidence

The ordinary Container Apps Job emits a private schema 2 execution receipt bound to its execution name, exact runner, evidence-gate and package-lock digests, loaded modules, report hashes and publication state. The validator requires Maester 3.0.0 and rejects schema 1 receipts. See the [execution evidence and readback contract](assessment-evidence.md).

The explicit `-EnableMaester300Evidence` diagnostic remains available for the stricter native result, report-marker and raw evidence checks. Run it only with the checked-in 3.0.0 lock. It emits its own receipt kind. Standard scheduled, approved custom and approved drift modes use the maintained runtime and the mode-specific gates.
