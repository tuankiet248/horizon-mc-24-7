#!/usr/bin/env python3
"""Python 3.10+, Horizon: apply dashboard settings after restoring an existing world."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def main():
    server_dir = Path(sys.argv[1])
    log_dir = server_dir / "logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    log_path = log_dir / "manager-config.log"

    def players(variable):
        names = list(dict.fromkeys(p.strip() for p in os.environ.get(variable, "").split(",") if p.strip()))
        if any(not re.fullmatch(r"[A-Za-z0-9_]{1,16}", name) for name in names):
            raise ValueError(f"Invalid Minecraft player name in {variable}")
        return names

    def run(*arguments):
        with log_path.open("a", encoding="utf-8") as output:
            result = subprocess.run(["horizon-server", "--dir", str(server_dir), *arguments], stdout=output, stderr=output)
        if result.returncode:
            raise RuntimeError("Cannot apply server settings; see encrypted logs/manager-config.log")

    operators = players("MC_OP_PLAYERS")
    allowed = list(dict.fromkeys(operators + players("MC_PLAYERS")))
    options = {
        "MC_MOTD": "server.motd", "MC_MAX_PLAYERS": "server.max_players",
        "MC_VIEW_DISTANCE": "server.view_distance", "MC_SIM_DISTANCE": "server.simulation_distance",
        "MC_GAMEMODE": "world.game_mode", "MC_DIFFICULTY": "world.difficulty",
    }
    assignments = [f"{key}={os.environ[name]}" for name, key in options.items() if name in os.environ]
    if "MC_ONLINE_MODE" in os.environ:
        assignments.append("server.online_mode=" + os.environ["MC_ONLINE_MODE"].lower())
    whitelist = os.environ.get("MC_WHITELIST", "auto").lower()
    if whitelist == "auto":
        whitelist = "true" if os.environ.get("MC_ONLINE_MODE", "false").lower() == "false" and allowed else "false"
    assignments.append("server.whitelist=" + whitelist)
    run("config", "set", *assignments)

    # Track names managed by this panel so removing one takes effect on the next boot.
    managed_path = server_dir / "managed-players.json"
    previous = json.loads(managed_path.read_text(encoding="utf-8")) if managed_path.exists() else {"operators": [], "allowed": []}
    for name in previous.get("operators", []):
        if name not in operators:
            run("deop", name)
    for name in previous.get("allowed", []):
        if name not in allowed:
            run("whitelist", "remove", name)
    for name in operators:
        run("op", name)
    for name in allowed:
        run("whitelist", "add", name)
    managed_path.write_text(json.dumps({"operators": operators, "allowed": allowed}), encoding="utf-8")
    print("[settings] Server settings, operators and whitelist applied.")


if __name__ == "__main__":
    main()
