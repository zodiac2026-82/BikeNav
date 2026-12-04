#!/usr/bin/env python3
"""Build a compact index of wide-road geometry and mapped crossing signals."""
import json
import sys
from collections import defaultdict
from math import hypot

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
        self.signals = {}
        self.explicitly_unsignalised = set()
        self.edges = defaultdict(list)
        self.motor_neighbours = defaultdict(set)
        self.roads = []
        self.sections = []

    def node(self, node):
        tags = node.tags
        if tags.get("crossing:signals") == "no":
            self.explicitly_unsignalised.add(node.id)
            return
        if tags.get("railway") not in {"crossing", "level_crossing"} and (
            tags.get("crossing") == "traffic_signals" or tags.get("crossing:signals") == "yes"
        ):
            self.crossings.add(node.id)
        if tags.get("highway") == "traffic_signals" and tags.get("traffic_signals") not in {
            "ramp_meter", "blinker", "level_crossing"
        }:
            self.signals[node.id] = tags.get("traffic_signals:direction")

    def way(self, way):
        highway = way.tags.get("highway")
        if highway is None or highway in {"proposed", "construction", "platform"}:
            return
        if any(not node.location.valid() for node in way.nodes):
            return
        ids = [node.ref for node in way.nodes]
        points = [(round(node.lat, 6), round(node.lon, 6)) for node in way.nodes]
        key = way.tags.get("name") or way.tags.get("ref") or way.id
        one_way = way.tags.get("oneway")
        forward_allowed = one_way != "-1"
        backward_allowed = one_way not in {"yes", "1", "true"} and (
            highway != "motorway" or one_way == "no"
        )
        for a, b, left, right in zip(ids, ids[1:], points, points[1:]):
            if a == b:
                continue
            length = hypot((right[0] - left[0]) * 111195, (right[1] - left[1]) * 91240)
            self.edges[b].append((a, key, length, "forward", forward_allowed))
            self.edges[a].append((b, key, length, "backward", backward_allowed))
            if highway in ROADS or highway in {"secondary_link", "tertiary_link"}:
                self.motor_neighbours[a].add(b)
                self.motor_neighbours[b].add(a)
        if wide_road(way.tags) and len(ids) >= 2:
            self.roads.append((ids, points, key, one_way in {"yes", "1", "true", "-1"} or highway == "motorway"))

    def approach_has_signal(self, junction, edge):
        previous = junction
        node, key, traveled, direction, _ = edge
        while traveled <= 40:
            if node in self.signals and self.signals[node] in {None, direction}:
                return True

            # A stop line beyond another branch may control a different junction.
            if len(self.motor_neighbours[node]) > 2:
                break
            options = [edge for edge in self.edges[node]
                       if edge[0] != previous and edge[1] == key and edge[4]]
            if len(options) != 1:
                break
            previous = node
            node, _, length, direction, _ = options[0]
            traveled += length
        return False

    def build(self):
        for ids, points, key, divided in self.roads:
            junctions, signals = [], []
            for i, node in enumerate(ids):
                adjacent = {edge[0] for edge in self.edges[node]}
                if len(adjacent) < 3 and node not in self.crossings:
                    continue

                junctions.append(i)
                if node in self.explicitly_unsignalised:
                    continue
                if node in self.crossings or (node in self.signals and self.signals[node] is None):
                    signals.append(i)
                    continue

                approaches = [edge for edge in self.edges[node] if edge[1] == key and edge[4]]
                # Every incoming direction on the road being crossed needs a mapped signal.
                if len({edge[0] for edge in approaches}) >= (1 if divided else 2) and all(
                    self.approach_has_signal(node, edge) for edge in approaches
                ):
                    signals.append(i)
            if junctions:
                self.sections.append({"points": points, "signals": signals,
                                      "junctions": junctions})


if __name__ == "__main__":
    index = CrossingIndex()
    index.apply_file(sys.argv[1], locations=True)
    index.build()
    assert index.sections and any(section["signals"] for section in index.sections)
    with open(sys.argv[2], "w", encoding="utf-8") as output:
        json.dump({"bounds": PILOT_BOUNDS, "roads": index.sections}, output, separators=(",", ":"))
    print(f"Indexed {len(index.sections)} candidate road sections for the pilot")
