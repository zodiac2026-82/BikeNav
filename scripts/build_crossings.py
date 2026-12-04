#!/usr/bin/env python3
"""Build a compact index of wide-road geometry and mapped crossing signals."""
import json
import sys

import osmium

PILOT_BOUNDS = [-34.98, 138.55, -34.87, 138.66]
ARTERIALS = {"trunk", "primary", "secondary", "tertiary"}
ROADS = ARTERIALS | {"motorway", "residential", "unclassified", "service",
                    "living_street", "trunk_link", "primary_link", "secondary_link"}


def lane_count(tags, key):
    value = tags.get(key, "")
    return int(value) if value.isdecimal() else 0


def wide_road(tags):
    """Also screen major one-way carriageways with missing lane counts."""
    highway = tags.get("highway")
    if highway not in ROADS:
        return False
    if tags.get("junction") == "roundabout":
        return False

    lanes = lane_count(tags, "lanes")
    forward = lane_count(tags, "lanes:forward")
    backward = lane_count(tags, "lanes:backward")
    one_way = tags.get("oneway") in {"yes", "1", "true", "-1"} or highway == "motorway"
    if one_way:
        return max(lanes, forward, backward) >= 2 or (
            not (lanes or forward or backward) and highway in ARTERIALS | {"motorway"}
        )
    if forward and backward:
        return forward >= 2 and backward >= 2
    return lanes >= 4 or (
        not (lanes or forward or backward) and highway in {"trunk", "primary"}
    )


class CrossingIndex(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.crossings = set()
        self.junction_signals = set()
        self.sections = []

    def node(self, node):
        tags = node.tags
        if tags.get("crossing:signals") == "no":
            return
        if tags.get("crossing") == "traffic_signals" or tags.get("crossing:signals") == "yes":
            self.crossings.add(node.id)
        elif (tags.get("highway") == "traffic_signals"
              and tags.get("traffic_signals:direction") is None
              and tags.get("traffic_signals") not in {"ramp_meter", "blinker"}):
            self.junction_signals.add(node.id)

    def way(self, way):
        if not wide_road(way.tags):
            return

        # A general intersection signal is useful on a single mapped carriageway.
        # Divided highways require a crossing-specific tag on each carriageway.
        divided = way.tags.get("oneway") in {"yes", "1", "true", "-1"} or (
            way.tags.get("highway") == "motorway"
        )
        nodes = [node for node in way.nodes if node.location.valid()]
        if len(nodes) != len(way.nodes) or len(nodes) < 2:
            return
        points = [[round(node.lat, 6), round(node.lon, 6)] for node in nodes]
        signal_indexes = [
            i for i, node in enumerate(nodes)
            if node.ref in self.crossings or (not divided and node.ref in self.junction_signals)
        ]
        self.sections.append({"points": points, "signals": signal_indexes})


if __name__ == "__main__":
    index = CrossingIndex()
    index.apply_file(sys.argv[1], locations=True)
    assert index.sections and any(section["signals"] for section in index.sections)
    with open(sys.argv[2], "w", encoding="utf-8") as output:
        json.dump({"bounds": PILOT_BOUNDS, "roads": index.sections}, output, separators=(",", ":"))
    print(f"Indexed {len(index.sections)} candidate road sections for the pilot")
