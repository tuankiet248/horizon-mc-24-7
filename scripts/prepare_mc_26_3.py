#!/usr/bin/env python3
"""
Headless Minecraft resource fetcher & verifier for Horizon Server (26.3+).
Reads Horizon's research-lock.json, fetches the pinned Mojang manifest, client.jar,
server.jar, and Maven libraries with SHA-1 verification, then runs horizon-prepare.
Zero third-party Python dependencies.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import platform
import subprocess
import sys
import urllib.request
from pathlib import Path

MOJANG_MANIFEST_URL = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
USER_AGENT = "horizon-headless-bootstrap/1.0"


def current_mojang_os() -> str:
    sys_name = platform.system().lower()
    if sys_name == "darwin":
        return "osx"
    if sys_name.startswith("win"):
        return "windows"
    return "linux"


def sha1_file(path: Path) -> str:
    h = hashlib.sha1()
    with path.open("rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def fetch_bytes(url: str, timeout: int = 60) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def download_verified(url: str, dest: Path, expected_sha1: str) -> Path:
    if dest.is_file() and sha1_file(dest) == expected_sha1:
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    last_err: Exception | None = None
    for _ in range(3):
        try:
            data = fetch_bytes(url, timeout=120)
            got = hashlib.sha1(data).hexdigest()
            if got != expected_sha1:
                raise ValueError(f"SHA-1 mismatch for {url}: got {got}, expected {expected_sha1}")
            tmp.write_bytes(data)
            tmp.replace(dest)
            return dest
        except Exception as exc:
            last_err = exc
    raise RuntimeError(f"Failed to download {url}: {last_err}")


def safe_relpath(rel: str) -> Path:
    if not rel or "\\" in rel or rel.startswith("/") or ":" in rel:
        raise ValueError(f"Unsafe artifact path: {rel}")
    parts = [p for p in rel.split("/") if p and p != "."]
    if not parts or any(p == ".." for p in parts):
        raise ValueError(f"Path traversal rejected: {rel}")
    return Path(*parts)


def rule_allows_library(lib: dict, target_os: str) -> bool:
    rules = lib.get("rules")
    if not rules:
        return True
    allowed = False
    for rule in rules:
        action = rule.get("action") == "allow"
        os_rule = rule.get("os")
        if os_rule is None:
            allowed = action
        else:
            name = os_rule.get("name")
            if name is None or name == target_os:
                allowed = action
    return allowed


def collect_library_jobs(manifest: dict, lib_root: Path, target_os: str) -> list[tuple[str, Path, str]]:
    jobs: list[tuple[str, Path, str]] = []
    seen: set[Path] = set()
    for lib in manifest.get("libraries", []):
        if not rule_allows_library(lib, target_os):
            continue
        downloads = lib.get("downloads") or {}
        artifact = downloads.get("artifact")
        if artifact and artifact.get("url") and artifact.get("sha1") and artifact.get("path"):
            dest = lib_root / safe_relpath(artifact["path"])
            if dest not in seen:
                seen.add(dest)
                jobs.append((artifact["url"], dest, artifact["sha1"]))
        classifiers = downloads.get("classifiers") or {}
        for key, clf in classifiers.items():
            if target_os in key or ("osx" if target_os == "osx" else target_os) in key:
                if clf.get("url") and clf.get("sha1") and clf.get("path"):
                    dest = lib_root / safe_relpath(clf["path"])
                    if dest not in seen:
                        seen.add(dest)
                        jobs.append((clf["url"], dest, clf["sha1"]))
    return jobs


def prepare_resources(horizon_root: Path, work_dir: Path, output_dir: Path, prepare_bin: Path) -> None:
    lock_path = horizon_root / "research-lock.json"
    if not lock_path.is_file():
        raise FileNotFoundError(f"research-lock.json not found in {horizon_root}")

    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    mc_lock = lock["minecraft"]
    version = mc_lock["version"]
    accepted_manifests = {mc_lock["manifest_sha1"], *mc_lock.get("accepted_manifest_sha1", [])}
    client_sha1 = mc_lock["client_sha1"]
    server_sha1 = mc_lock["server_sha1"]

    print(f"[prepare] Horizon target Minecraft version: {version} (Java {mc_lock.get('java_major', 25)})")
    vm = json.loads(fetch_bytes(MOJANG_MANIFEST_URL).decode("utf-8"))
    entry = next((v for v in vm.get("versions", []) if v.get("id") == version), None)
    if not entry:
        raise RuntimeError(f"Minecraft {version} not found in Mojang version_manifest_v2.json")

    if entry["sha1"] not in accepted_manifests:
        raise RuntimeError(
            f"Mojang manifest SHA-1 ({entry['sha1']}) not yet in research-lock.json accepted set"
        )

    mc_dir = work_dir / "minecraft"
    manifest_dest = mc_dir / "versions" / version / f"{version}.json"
    download_verified(entry["url"], manifest_dest, entry["sha1"])
    manifest = json.loads(manifest_dest.read_text(encoding="utf-8"))

    client_info = manifest["downloads"]["client"]
    server_info = manifest["downloads"]["server"]
    if client_info["sha1"] != client_sha1 or server_info["sha1"] != server_sha1:
        raise RuntimeError("Pinned client/server SHA-1 in research-lock.json differs from Mojang manifest")

    client_dest = mc_dir / "versions" / version / f"{version}.jar"
    server_dest = work_dir / "server.jar"
    target_os = current_mojang_os()
    jobs = [
        (client_info["url"], client_dest, client_sha1),
        (server_info["url"], server_dest, server_sha1),
        *collect_library_jobs(manifest, mc_dir / "libraries", target_os),
    ]

    print(f"[prepare] Downloading & SHA-1 verifying {len(jobs)} official Mojang artifacts ({target_os})...")
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
        futures = [pool.submit(download_verified, url, dest, digest) for url, dest, digest in jobs]
        for fut in concurrent.futures.as_completed(futures):
            fut.result()

    output_dir.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(prepare_bin),
        "--prepare",
        "--root",
        str(horizon_root),
        "--minecraft-dir",
        str(mc_dir),
        "--server-jar",
        str(server_dest),
        "--output",
        str(output_dir),
    ]
    print(f"[prepare] Running: {' '.join(cmd)}")
    env = os.environ.copy()
    # shortcut: cap exporter worker threads to 4 on CI runners so peak JVM RSS stays < 2.2 GiB, raise if >= 32 GiB RAM
    env.setdefault("HORIZON_PREPARE_JOBS", "4")
    subprocess.run(cmd, check=True, env=env)

    manifest_out = output_dir / "horizon-resources.json"
    registries_out = output_dir / "registries.json"
    if not manifest_out.is_file() or not registries_out.is_file():
        raise RuntimeError(f"Preparation incomplete: missing horizon-resources.json or registries.json in {output_dir}")
    print(f"[prepare] Prepared resources verified at {output_dir}")


def run_self_test() -> None:
    assert safe_relpath("org/lwjgl/lwjgl/3.4.3/lwjgl-3.4.3.jar") == Path("org/lwjgl/lwjgl/3.4.3/lwjgl-3.4.3.jar")
    for bad in ("../evil.jar", "/abs/path.jar", "C:/win.jar", "a\\b.jar", ""):
        try:
            safe_relpath(bad)
            raise AssertionError(f"Expected ValueError for {bad}")
        except ValueError:
            pass

    osx_only = {"rules": [{"action": "allow", "os": {"name": "osx"}}]}
    non_osx = {"rules": [{"action": "allow"}, {"action": "disallow", "os": {"name": "osx"}}]}
    assert not rule_allows_library(osx_only, "linux")
    assert rule_allows_library(osx_only, "osx")
    assert rule_allows_library(non_osx, "linux")
    assert not rule_allows_library(non_osx, "osx")

    vm = json.loads(fetch_bytes(MOJANG_MANIFEST_URL).decode("utf-8"))
    v263 = next((v for v in vm.get("versions", []) if v.get("id") == "26.3"), None)
    assert v263 is not None and len(v263["sha1"]) == 40, "Mojang 26.3 entry missing"
    print(f"[self-test] OK (Mojang 26.3 manifest sha1={v263['sha1']})")


def main() -> int:
    parser = argparse.ArgumentParser(description="Prepare Minecraft 26.3 resources for horizon-server")
    parser.add_argument("--self-test", action="store_true", help="Run assertions and Mojang manifest check")
    parser.add_argument(
        "--horizon-root",
        type=Path,
        default=Path.home() / ".local/share/horizon/current",
        help="Horizon release folder containing research-lock.json",
    )
    parser.add_argument(
        "--prepare-bin",
        type=Path,
        default=Path.home() / ".local/bin/horizon-prepare",
        help="Path to horizon-prepare executable",
    )
    parser.add_argument(
        "--work-dir",
        type=Path,
        default=Path("/tmp/horizon-mc-bootstrap"),
        help="Scratch directory for Mojang jars and libraries",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path.home() / ".local/share/horizon/game-files/horizon-client/26.3",
        help="Destination folder for prepared game files",
    )
    args = parser.parse_args()

    if args.self_test:
        run_self_test()
        return 0

    prepare_resources(args.horizon_root.resolve(), args.work_dir.resolve(), args.output.resolve(), args.prepare_bin)
    return 0


if __name__ == "__main__":
    sys.exit(main())
