import json
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_set_route_resolves_selected_worker_from_routing_config():
    queue = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    config = json.loads((ROOT / "config" / "routing.default.json").read_text(encoding="utf-8"))
    route = re.search(r"function Set-Route \{(?P<body>.*?)\n\}\nfunction Get-Step", queue, re.DOTALL)

    assert route, "queue.ps1 must define Set-Route"
    body = route.group("body")
    assert '"$([int]$P.level)"' in body
    assert "$row.ladder" in body
    assert re.search(r"\$cfg\.workers\.\$worker", body), "selected worker must resolve through the routing table's workers setting"
    assert "-split ':'" in body, "ladder entries retain worker:model shape"
    assert "workers" in config and isinstance(config["workers"], dict)
    assert isinstance(config["levels"], dict)
    assert all(isinstance(row.get("ladder"), list) for row in config["levels"].values())
