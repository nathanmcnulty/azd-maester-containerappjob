"""Linux-only offline integration proof. No registry, Docker daemon or cloud CLI."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PS = ["pwsh", "-NoLogo", "-NoProfile", "-NonInteractive"]
ENGINE = "powershell-7.6.6-linux-x64.tar.gz"
LOCK = "runtime-packages.lock.json"
CANDIDATE = HERE / "candidate.lock.json"
FLAGS = ["-ValidateRuntimeOnly", "-EnableMaester300Evidence"]
CMD = ["/bin/sh", "/opt/maester/Start-MaesterContainerJob.sh", "acr"]
NS = ["unshare", "--user", "--map-root-user", "--net", "--mount", "--propagation", "private"]


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def run(argv, env, reject=None):
    # Keep all child processes in a fresh network namespace, including the
    # actual launcher, its bootstrap interpreter and module extraction.
    proc = subprocess.run(NS + argv, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
    if reject is not None:
        if proc.returncode == 0 or reject not in proc.stdout or '"validation"' in proc.stdout:
            raise RuntimeError(f"Expected refusal {reject!r}, got {proc.returncode}: {proc.stdout[-800:]}")
    elif proc.returncode:
        raise RuntimeError(f"Unexpected process exit {proc.returncode}: {proc.stdout[-1000:]}")
    return proc.stdout


def check_receipt(text, version):
    marker = text.index('{\n  "validation":')
    result = json.loads(text[marker:])
    expected = {p["name"]: p["version"] for p in json.loads(CANDIDATE.read_bytes())["packages"][:5]}
    expected["Maester"] = version
    require(result["validation"] == "runtime-only" and result["powerShell"] == "7.6.6"
            and result["architecture"] == "X64" and result["dotnet"].startswith("10.")
            and result["modules"] == expected, "Unexpected runtime receipt")
    print("PASS", json.dumps(result, sort_keys=True), flush=True)


def prepare(work, packages, env):
    packet = work / "packet"
    builder = PS + ["-File", HERE / "New-CajOfflinePackage.ps1", "-PackageDirectory", packages]
    build = builder + ["-CandidateLock", CANDIDATE, "-OutputDirectory", packet]
    run(build, env, "package.optIn")
    opt = builder + [FLAGS[1], "-CandidateLock"]
    for lock in [ROOT / LOCK, work / "changed.json", work / "sparse.json"]:
        if lock.name == "changed.json":
            lock.write_bytes(CANDIDATE.read_bytes() + b"\n")
        elif lock.name == "sparse.json":
            partial = json.loads(CANDIDATE.read_bytes())
            partial["packages"] = partial["packages"][:5]
            lock.write_text(json.dumps(partial))
        run(opt + [lock, "-OutputDirectory", packet], env, "package.pin")
    missing = work / "missing"
    missing.mkdir()
    shutil.copy(packages / ENGINE, missing)
    incomplete = PS + ["-File", HERE / "New-CajOfflinePackage.ps1", FLAGS[1], "-PackageDirectory", missing,
                       "-CandidateLock", CANDIDATE, "-OutputDirectory", packet]
    run(incomplete, env, "Az.Accounts")
    for item in json.loads(CANDIDATE.read_bytes())["packages"][:5]:
        shutil.copy(packages / f"{item['name']}.{item['version']}.nupkg", missing)
    run(incomplete, env, "ExchangeOnlineManagement")
    (missing / "ExchangeOnlineManagement.3.10.1.nupkg").write_bytes(b"wrong bytes")
    run(incomplete, env, "package.pin/ExchangeOnlineManagement")
    require(not packet.exists(), "Unexpected output after refusal")
    print("PASS no switch, stable, changed and incomplete lock, missing, five-only and corrupt inputs refused", flush=True)
    run(build + [FLAGS[1]], env)
    pin = digest(packet / "manifest.json")
    require(pin == "311eea1f6e9860d7a26f6e4c21ef4d3941d7e5206703f85aea466af88b3271cc", "Manifest drift")
    verify = opt + [CANDIDATE, "-VerifyDirectory", packet, "-ExpectedManifestSha256"]
    run(verify + [pin], env)
    run(verify + ["0" * 64], env, "package.pin")
    manifest = json.loads((packet / "manifest.json").read_text())
    require(not manifest["activation"] and manifest["acr"]["imageDigest"] is None, "Invalid scope")
    outer = (ROOT / "scripts/Start-MaesterRuntimeBootstrap.sh").read_text()
    expected = outer.replace(" nonacr &", " nonacr " + " ".join(FLAGS) + " &")
    bootstrap_pin = digest(packet / "bootstrap.ps1")
    checksum = f"""printf '%s  %s\\n' '{bootstrap_pin}' "$owned_dir/bootstrap.ps1" | sha256sum --check --strict - >/dev/null"""
    expected = expected.replace("unset MAESTER_RUNTIME_BOOTSTRAP", "unset MAESTER_RUNTIME_BOOTSTRAP\n" + checksum)
    require(expected != outer and (packet / "outer.sh").read_text() == expected and
            manifest["nonacr"]["command"] == ["/bin/sh", "-c", expected] and
            manifest["acr"]["command"] == CMD + FLAGS, "Command mismatch")
    print("PASS independent rebuild", pin, flush=True)
    print("ZIP", manifest["nonacr"]["sha256"], "ACR inputs", manifest["acr"]["sha256"], flush=True)
    # Substituting an artifact and recomputing the manifest must fail even
    # if the caller mistakenly trusts the changed manifest's digest.
    for key, name in [("acr", "acr-inputs.zip"), ("nonacr", "nonacr.zip")]:
        altered = work / key
        shutil.copytree(packet, altered)
        with (altered / name).open("ab") as f:
            f.write(b"extra")
        fake = json.loads((altered / "manifest.json").read_text())
        fake[key]["sha256"] = digest(altered / name)
        fake[key]["size"] += 5
        (altered / "manifest.json").write_text(json.dumps(fake, separators=(",", ":")))
        run(opt + [CANDIDATE, "-VerifyDirectory", altered, "-ExpectedManifestSha256",
                   digest(altered / "manifest.json")], env, "package.pin")
    print("PASS both rehashed substitutions refused", flush=True)
    return packet, manifest


def nonacr(work, packet, manifest, env):
    bootstrap = (packet / "bootstrap.ps1").read_bytes()
    args = manifest["nonacr"]["command"]
    local = dict(env, CAJ_OFFLINE_ZIP=str(packet / "nonacr.zip"),
                 MAESTER_RUNTIME_BOOTSTRAP=base64.b64encode(bootstrap).decode())
    print("Non-ACR outer /bin/sh -c with local ZIP transport", flush=True)
    check_receipt(run(args, local), "3.0.0")
    changed_loader = base64.b64encode(bootstrap + b" ").decode()
    run(args, dict(local, MAESTER_RUNTIME_BOOTSTRAP=changed_loader), "checksum did NOT match")
    # Actual stock outer handoff has no flags. The validation-only launcher
    # refuses it before it can enter the runner.
    for replacement in ["", " -ValidateRuntimeOnly", " -EnableMaester300Evidence"]:
        refused = args[2].replace(" " + " ".join(FLAGS) + " &", replacement + " &")
        run(args[:2] + [refused], local, "package.command")
    changed = work / "bad.zip"
    shutil.copy(packet / "nonacr.zip", changed)
    with changed.open("r+b") as stream:
        stream.write(b"X")
    run(args, dict(local, CAJ_OFFLINE_ZIP=str(changed)), "package.archiveDigest")
    print("PASS stripped outer flags and same-size ZIP corruption refused", flush=True)
    require(not list(work.glob("maester-bootstrap.*")), "Outer cleanup failed")


def acr(work, packet, manifest, env):
    image = work / "layout"
    with zipfile.ZipFile(packet / "acr-inputs.zip") as archive:
        archive.extractall(image)
    engine = image / "opt/microsoft/powershell/7"
    engine.mkdir(parents=True)
    run(["tar", "--no-same-owner", "-xzf", image / ENGINE, "-C", engine], env)
    (engine / "pwsh").chmod(0o755)
    modules = image / "share/powershell/Modules"
    modules.mkdir(parents=True)
    runner = image / "opt/maester"
    require(digest(runner / LOCK) == digest(CANDIDATE), "ACR lock drift")
    check = runner / "Invoke-MaesterContainerJob.ps1"
    require("Connect-AzAccount -Identity" not in check.read_text(), "Live entry point in probe")
    run(PS + ["-File", check, FLAGS[1]], env, "package.validationOnly")
    run(PS + ["-File", check, FLAGS[0]], env, "package.validationOnly")
    run([engine / "pwsh", *PS[1:], "-File", image / "Install-LockedModules.ps1",
         "-LockPath", runner / LOCK, "-PackageDirectory", image / "packages",
         "-DestinationRoot", modules], env)
    # Bind disposable trees in this child's private mount namespace only.
    # The literal Docker/Bicep paths and PSModulePath are never rewritten.
    mounts = ["/bin/sh", "-ec", """
mount --bind "$1/opt" /opt
mount --bind "$1/share" /usr/local/share
shift
exec "$@"
""", "offline", image]
    args = manifest["acr"]["command"]
    print("ACR command", args, flush=True)
    check_receipt(run(mounts + args, env), "3.0.0")
    for flags in [[], FLAGS[:1], FLAGS[1:], FLAGS[::-1], FLAGS + [FLAGS[1]]]:
        run(mounts + CMD + flags, env, "package.command")
    with (runner / LOCK).open("ab") as f:
        f.write(b"\n")
    run(mounts + args, env, "checksum did NOT match")
    run(PS + ["-File", check, *FLAGS], env, "package.lock")
    print("PASS direct execution guards, ACR missing, reversed, duplicate switches and lock drift refused", flush=True)


def stable(work, packet, manifest, packages, env):
    # Independent stock 2.3 smoke using the same local transport with a new
    # ZIP pin. Exercise the actual runner's two opposite lock/switch errors.
    build = """
$ErrorActionPreference = 'Stop'
Import-Module ./scripts/Maester-RuntimeFiles.psm1
$stage = New-MaesterRuntimeStaging -PackageDirectory $env:PKGS -PowerShellArchive "$env:PKGS/powershell-7.6.6-linux-x64.tar.gz"
try {
  $zip = New-MaesterRuntimeBundle -Staging $stage
  [IO.File]::Move($zip.Path,$env:STABLE)
} finally { Remove-Item -Recurse -Force -LiteralPath $stage.Path }
"""
    path = work / "stable.zip"
    run(PS + ["-Command", build], dict(env, PKGS=str(packages), STABLE=str(path)))
    loader = (packet / "bootstrap.ps1").read_text()
    pin = manifest["nonacr"]
    loader = loader.replace(pin["sha256"], digest(path)).replace(str(pin["size"]), str(path.stat().st_size))
    smoke = (ROOT / "scripts/validation/Start-RuntimeOnlySmoke.sh").read_text()
    check_receipt(run(["/bin/sh", "-c", smoke], dict(env, CAJ_OFFLINE_ZIP=str(path),
                  MAESTER_RUNTIME_BOOTSTRAP=base64.b64encode(loader.encode()).decode())), "2.3.0")
    for label, zip_path, flags, error in [
        ("stable", path, FLAGS, "assessment.v3.candidateLockRequired"),
        ("candidate", packet / "nonacr.zip", FLAGS[:1], "assessment.v3.explicitEnablementRequired")
    ]:
        folder = work / label
        folder.mkdir()
        with zipfile.ZipFile(zip_path) as archive:
            archive.extract(LOCK, folder)
        shutil.copy(ROOT / "scripts/Invoke-MaesterContainerJob.ps1", folder)
        run(PS + ["-File", folder / "Invoke-MaesterContainerJob.ps1", *flags], env, error)
    print("PASS stable smoke and both runner lock/switch mismatches", flush=True)


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--packages", type=Path, required=True)
    parser.add_argument("--enable-maester300-evidence", action="store_true", required=True)
    options = parser.parse_args()
    packages = options.packages.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="caj-packaging-") as folder:
        work = Path(folder)
        env = dict(PATH=str(Path(shutil.which("pwsh")).resolve().parent) + ":/usr/bin:/bin",
                   LANG="C.UTF-8", HOME=str(work), TMPDIR=folder, TEMP=folder, TMP=folder,
                   XDG_DATA_HOME=str(work / "data"), XDG_CACHE_HOME=str(work / "cache"),
                   XDG_CONFIG_HOME=str(work / "config"), DOTNET_PROCESSOR_COUNT="2",
                   POWERSHELL_TELEMETRY_OPTOUT="1", POWERSHELL_UPDATECHECK="Off")
        packet, manifest = prepare(work, packages, env)
        nonacr(work, packet, manifest, env)
        acr(work, packet, manifest, env)
        stable(work, packet, manifest, packages, env)
        require(not list(work.glob("maester-runtime.*")), "Runtime cleanup failed")
        print("PASS offline import validation only. No image or activation.", flush=True)


if __name__ == "__main__":
    main()
