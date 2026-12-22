"""Turn the checked-in 2D OSM subsets into Sculta scripts, then pack Sculta's checked OBJ exports.

Only 'prepare' uses Shapely, for planar GIS operations. See data/campus-3d/README.md.
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
import math
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "data/campus-3d"
RES = ROOT / "NEU-Lumen/Resources"
ORIGINS = {"nanhu": (123.412, 41.7632), "hunnan": (123.41813, 41.65085)}
BOUNDARY = {"nanhu": "53573481", "hunnan": "580208792"}
# Outer/inner members in the published Hunnan local way subset.
COURTS = {
    "1110541727": ["1115242837", "1115242838"],
    "1110541732": ["1115242839", "1115242840"],
    "1115242833": ["1115242832"],
    "1110541735": ["1348973952"],
    "1110541736": ["1348973953"],
    "1110541737": ["1348973954"],
}
COLORS = {
    "land": "DCE7D8", "park": "B9D9BA", "grove": "9DCAB0", "pond": "79C3D5",
    "path": "FFFCF3", "track": "D69079", "field": "6CBA99", "court": "77BABC", "lot": "C3D2D4",
    "hall": "D9C0AA", "roof": "FFF3DF", "library": "E59869", "classroom": "6099C4",
    "terrace": "A3D7EB", "rim": "E3F5FF", "plate": "DDECF9", "frame": "82BDD7",
}


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, rows):
    path.write_text("[\n" + ",\n".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in rows)
                    + "\n]\n", encoding="utf-8", newline="\n")


def project(lon, lat, site):
    x, y = ORIGINS[site]
    return [round((lon - x) * 111320 * math.cos(math.radians(y)), 2), round((lat - y) * 111320, 2)]


def extract(path):
    """Keep the campus subset and no history, editing account or user metadata."""
    from shapely.geometry import LineString, Polygon

    root = ElementTree.parse(path).getroot()
    coords = {n.get("id"): project(float(n.get("lon")), float(n.get("lat")), "nanhu") for n in root.findall("node")}
    keep = {"name", "building", "building:levels", "highway", "leisure", "sport", "landuse"}
    ways = {way.get("id"): ({t.get("k"): t.get("v") for t in way.findall("tag") if t.get("k") in keep},
                            [coords[n.get("ref")] for n in way.findall("nd")]) for way in root.findall("way")}
    campus = Polygon(ways[BOUNDARY["nanhu"]][1])
    rows = []
    for key, (tags, points) in ways.items():
        if key in (BOUNDARY["nanhu"], "87664783", "846226462") or (
            ("highway" in tags and campus.intersects(LineString(points))) or
            (tags.keys() & {"building", "leisure", "landuse"} and campus.covers(LineString(points).centroid))
        ):
            rows.append([key, tags, points])
    save(SRC / "nanhu-ways.json", rows)


def number(value):
    value = round(value, 2)
    return str(int(value)) if value == int(value) else str(value)


def loop(ring):
    return "[" + ",".join(f"({number(x)},{number(y)})" for x, y in list(ring.coords)[:-1]) + "]"


def polygons(geometry):
    if geometry.is_empty or geometry.area < 1:
        return
    if geometry.geom_type == "Polygon":
        yield geometry
    else:
        for part in geometry.geoms:
            yield from polygons(part)


def road_sections(part):
    from shapely.geometry import box
    if len(part.interiors) <= 2:
        yield part
        return
    x0, y0, x1, y1 = part.bounds
    cut = sorted(r.centroid.y for r in part.interiors)[len(part.interiors) // 2]
    for region in (box(x0, y0, x1, cut), box(x0, cut, x1, y1)):
        for section in polygons(part.intersection(region)):
            yield from road_sections(section)


class Script:
    def __init__(self):
        self.lines = []

    def extrude(self, kind, polygon, z0, z1, building_ids=()):
        from shapely import set_precision
        from shapely.geometry.polygon import orient

        color = ",".join(str(round(v / 255, 3)) for v in bytes.fromhex(COLORS[kind]))
        for shape in polygons(set_precision(polygon, 0.01)):
            shape = orient(shape, sign=1)
            assert shape.is_valid
            name = "_".join([kind, str(len(self.lines)), *building_ids])
            holes = ",holes=[" + ",".join(loop(h) for h in shape.interiors) + "]" if shape.interiors else ""
            self.lines.append(f"{name} = extrude2d({loop(shape.exterior)},{number(z0)},{number(z1)}{holes}) | color({color})")

    def write(self, site):
        (SRC / f"{site}.sculta").write_text('units("m")\n' + "\n".join(self.lines) + "\n", encoding="ascii", newline="\n")
        print(site, len(self.lines), "solids")


def campus_script(site):
    from shapely import union_all
    from shapely.geometry import LineString, Polygon, box

    data = {key: (tags, points) for key, tags, points in read(SRC / f"{site}-ways.json")}
    campus = Polygon(data[BOUNDARY[site]][1])
    m = Script()
    m.extrude("land", campus, -11, 0)
    groups = {"park": [], "grove": [], "pond": [], "lot": [], "path": [], "track": [], "field": [], "court": []}
    for key, (tags, points) in data.items():
        if "highway" in tags:
            radius = {"footway": 1.65, "path": 1.65, "service": 3.8}.get(tags["highway"], 5.2)
            groups["path"].append(LineString(points).buffer(radius, cap_style="flat", join_style="mitre"))
        elif points[0] == points[-1]:
            layer = None
            if tags.get("landuse") in ("grass", "meadow"):
                layer = "park"
            elif tags.get("landuse") == "forest":
                layer = "grove"
            elif tags.get("natural") in ("water", "wetland"):
                layer = "pond"
            elif tags.get("amenity") == "parking":
                layer = "lot"
            elif key in ("87664783", "846226462"):
                layer = "track"
            elif tags.get("leisure") == "pitch":
                layer = "field" if Polygon(points).area > 4000 else "court"
            if layer:
                groups[layer].append(Polygon(points).buffer(0))
    buildings = {b["id"]: b for b in read(RES / "PathlyCatalog.json")["buildings"]}
    links = {}
    for item in read(ROOT / "data/campus-entrance-alignment.json")["buildings"]:
        for source in item["footprintSources"]:
            links.setdefault(source.split("/")[-1], []).append(item["buildingID"])
    holes = {k for group in COURTS.values() for k in group}
    built = []

    def building(shape, owners, tags):
        built.append(shape)
        if owners:
            stories = max(max(f["id"] for f in buildings[b]["floors"]) for b in owners)
            height = 4.2 * stories
            m.extrude("classroom", shape, 0, height, owners)
            m.extrude("rim", shape, height, height + 1.5, owners)
            inset = shape.buffer(-2.3, join_style="mitre").simplify(0.25)
            m.extrude("terrace", inset, height + 1.5, height + 3, owners)
        else:
            library = "图书馆" in tags.get("name", "")
            height = 29 if library else {"dormitory": 20, "stadium": 9}.get(tags.get("building"), 14)
            m.extrude("library" if library else "hall", shape, 0, height)
            m.extrude("roof", shape.buffer(-1.1, join_style="mitre").simplify(0.25), height, height + 1.5)

    for key, (tags, points) in data.items():
        if key in holes or not ("building" in tags or key in COURTS or key in links):
            continue
        shape = Polygon(points, [data[inner][1] for inner in COURTS.get(key, [])]).buffer(0)
        if not campus.covers(shape.centroid):
            continue
        if key == "1110541727":
            # Separate selectable wings across the narrow link between the courtyards.
            building(shape.intersection(box(-300, 200, -123.93, 400)), ["JiQiRen"], tags)
            building(shape.intersection(box(-123.65, 200, 0, 400)), ["JianZhu"], tags)
        else:
            building(shape, sorted(links.get(key, [])), tags)
    # Give each land use its own inlay sitting on the base. Clip streets where
    # the published center lines run into buildings and remove sub-metre slivers.
    occupied = union_all(built)
    for kind, parts in reversed(groups.items()):
        area = union_all(parts).intersection(campus).simplify(0.28)
        area = area.difference(occupied.buffer(0.6, join_style="mitre"))
        area = area.buffer(-0.55, join_style="mitre").buffer(0.55, join_style="mitre").simplify(0.12)
        occupied = occupied.union(area)
        # Break up street networks before tessellation (at most 32 holes per extrusion).
        for polygon in polygons(area):
            x0, y0, x1, y1 = polygon.bounds
            if max(x1 - x0, y1 - y0) < 255:
                m.extrude(kind, polygon, 0, 2)
                continue
            for y in range(-640, 640, 160):
                for x in range(-640, 640, 160):
                    tiles = polygon.intersection(box(x, y, x + 160, y + 160))
                    for part in polygons(tiles):
                        for section in road_sections(part):
                            if section.area > 8:
                                m.extrude(kind, section, 0, 2)
    m.write(site)


def prepare():
    from shapely.geometry import Polygon

    for site in ORIGINS:
        campus_script(site)
    floor = Script()
    edge = Polygon([(-50, -48), (-48, -50), (48, -50), (50, -48), (50, 48), (48, 50), (-48, 50), (-50, 48)])
    floor.extrude("plate", edge, -2.5, 0)
    floor.extrude("frame", edge.buffer(1.1, join_style="mitre").difference(edge.buffer(0.08, join_style="mitre")), -2.5, 0)
    floor.write("floor")


def pack_part(name, vertices, faces):
    """Losslessly encode the indexed side loops of a vertical Sculta extrusion."""
    kind, order, *ids = name.split("_")
    assert kind in COLORS
    edges = Counter((a, b) for face in faces for a, b in zip(face, face[1:] + face[:1]))
    assert edges and all(a != b and count == edges[b, a] == 1 for (a, b), count in edges.items()), name
    low, high = sorted({point[2] for point in vertices.values()})
    successors = {}
    for face in faces:
        if len({vertices[i][2] for i in face}) == 1:
            continue
        assert len(face) == 4
        bottom = [(a, b) for a, b in zip(face, face[1:] + face[:1]) if vertices[a][2] == vertices[b][2] == low]
        (a, b), = bottom
        assert a not in successors
        successors[a] = b
    assert len(successors) * 2 == len(vertices)
    rings = []
    while successors:
        start = cursor = next(iter(successors))
        row = []
        while True:
            row.extend(vertices[cursor][:2])
            cursor = successors.pop(cursor)
            if cursor == start:
                break
        assert len(row) >= 6
        rings.append(row)
    return int(order), dict(kind=kind, bottom=low, top=high, owners=ids, rings=rings)


def pack(folder):
    for site in (*ORIGINS, "floor"):
        names = [line.split(" = ")[0] for line in (SRC / f"{site}.sculta").read_text().splitlines() if " = " in line]
        parts = {}
        index = 0
        for line in (folder / f"{site}.obj").read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#"):
                continue
            tag, *fields = line.split()
            if tag == "o":
                vertices, faces = {}, []
                parts[fields[0]] = (vertices, faces)
            elif tag == "v":
                index += 1
                vertices[index] = tuple(map(float, fields))
            elif tag == "f":
                faces.append(list(map(int, fields)))
            else:
                raise ValueError(f"Unknown OBJ record {tag}")
        assert set(parts) == set(names)
        records = sorted(pack_part(name, *mesh) for name, mesh in parts.items())
        assert [i for i, _ in records] == list(range(len(parts)))
        save(RES / f"Campus3D{site.title()}.json", [record for _, record in records])
        print(f"{site}: {len(parts)} Sculta solids, {index} vertices")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("extract", "prepare", "pack"))
    parser.add_argument("path", nargs="?", type=Path)
    args = parser.parse_args()
    if args.command == "prepare":
        prepare()
    elif args.path is None:
        parser.error("supply a source XML path or Sculta export folder")
    elif args.command == "extract":
        extract(args.path)
    else:
        pack(args.path)
