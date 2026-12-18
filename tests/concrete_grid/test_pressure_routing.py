#!/usr/bin/env python3
"""T5.2.2 - Pressure-aware /meta and load-aware 307 redirects."""

import gridlib as g


def test_pressure_routing():
    g.new_workdir()
    g.extra_env(ROCK_MAX_MSGS=1000, ROCK_PARTITIONS=3)
    g.up("node0", "node1", "node2")
    for service in ("node0", "node1", "node2"):
        g.wait_live(service)

    # Fill Node 1 to 95% so its Grid slot latches PRESSURE.
    status = g.request("node1", "POST", "/mpub/fill", body=b"x\n" * 950)[0]
    assert status == 200, "/mpub fill answered %s" % status

    def pressure_seen():
        document = g.meta("node0")
        node1 = g.node_entry(document, 1)
        node2 = g.node_entry(document, 2)
        if not node1 or not node2:
            return None
        if node1.get("state") == "pressure" and node2.get("state") == "online":
            return document
        return None

    document = g.wait_for(pressure_seen, timeout=5, what="pressure on node 1")
    assert g.node_entry(document, 1)["util"] >= 900

    status, headers, _ = g.request("node0", "POST", "/pub/orders",
                                {"X-Roca-Key": "Ftest"}, b"payload")
    assert status == 307, "foreign key answered %s" % status
    location = headers.get("Location", "")
    assert "10.10.0.12:8080" in location, "redirect went to %r" % location
    print("[PASS] T5.2.2 node1 pressure reported; 307 prefers node2 (%s)" % location)


if __name__ == "__main__":
    try:
        test_pressure_routing()
    finally:
        g.down()
