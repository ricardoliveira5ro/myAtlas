#!/usr/bin/env python3
"""Audit OpenStreetMap administrative boundaries for one country.

Reads a GeoJSONSeq export of boundary relations (see AUDIT.md for the exact
osmium commands) and reports whether the chosen city level is usable as the
Atlas place catalogue. Standard library only; nothing is written anywhere.

Example:
    python3 audit_boundaries.py portugal-boundaries.geojsonseq \
        --country PT --city-level 7 --region-levels 6 4 \
        --check Lisboa Setúbal Sintra Porto "Vila Nova de Gaia" Albufeira \
        --locate Cabril Campanhã
"""

import argparse
import json
import sys
from collections import Counter, defaultdict


def read_features(path):
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.lstrip("\x1e").strip()
            if line:
                yield json.loads(line)


def outer_rings(geometry):
    if geometry["type"] == "Polygon":
        return [geometry["coordinates"][0]]
    return [polygon[0] for polygon in geometry["coordinates"]]


def all_rings(geometry):
    if geometry["type"] == "Polygon":
        return geometry["coordinates"]
    return [ring for polygon in geometry["coordinates"] for ring in polygon]


def ring_area_and_centroid(ring):
    area = cx = cy = 0.0
    for (x1, y1), (x2, y2) in zip(ring, ring[1:]):
        cross = x1 * y2 - x2 * y1
        area += cross
        cx += (x1 + x2) * cross
        cy += (y1 + y2) * cross
    if area == 0:
        return 0.0, ring[0]
    return abs(area / 2), (cx / (3 * area), cy / (3 * area))


def representative_point(geometry):
    """Centroid of the largest outer ring (good enough for an audit)."""
    return max((ring_area_and_centroid(r) for r in outer_rings(geometry)), key=lambda t: t[0])[1]


def contains(geometry, point):
    """Even-odd ray casting over every ring, so holes are respected."""
    x, y = point
    inside = False
    for ring in all_rings(geometry):
        for (x1, y1), (x2, y2) in zip(ring, ring[1:]):
            if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
                inside = not inside
    return inside


def relation_id(feature):
    """osmium names areas `a<n>`; odd n is relation (n-1)/2, even n is way n/2."""
    raw = str(feature.get("id", ""))
    if raw.startswith("a") and raw[1:].isdigit() and int(raw[1:]) % 2 == 1:
        return f"r{(int(raw[1:]) - 1) // 2}"
    return None


def label(feature):
    props = feature["properties"]
    return props.get("name:en") or props.get("name", "?")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("export", help="GeoJSONSeq from `osmium export --add-unique-id=type_id`")
    parser.add_argument("--country", required=True, help="ISO 3166-1 alpha-2 code, e.g. PT")
    parser.add_argument("--city-level", required=True, help="OSM admin_level used as 'city'")
    parser.add_argument("--region-levels", nargs="+", required=True,
                        help="OSM admin_levels tried in order for the region shown in search, e.g. 6 4")
    parser.add_argument("--check", nargs="*", default=[], help="city names that must exist exactly once")
    parser.add_argument("--locate", nargs="*", default=[], help="point names (villages, parishes) to resolve to a city")
    args = parser.parse_args()

    areas, points = [], []
    for feature in read_features(args.export):
        geometry = feature.get("geometry") or {}
        if geometry.get("type") in ("Polygon", "MultiPolygon") and relation_id(feature):
            feature["id"] = relation_id(feature)
            areas.append(feature)
        elif geometry.get("type") == "Point":
            points.append(feature)

    country = next(
        (f for f in areas
         if f["properties"].get("admin_level") == "2" and f["properties"].get("ISO3166-1") == args.country),
        None,
    )
    if country is None:
        sys.exit(f"No admin_level=2 area with ISO3166-1={args.country} in {args.export}")

    def in_country(feature):
        return contains(country["geometry"], representative_point(feature["geometry"]))

    candidates = [f for f in areas if f["properties"].get("admin_level") == args.city_level]
    cities = [f for f in candidates if in_country(f)]
    regions = {
        level: [f for f in areas if f["properties"].get("admin_level") == level and in_country(f)]
        for level in args.region_levels
    }

    def region_of(point):
        for level in args.region_levels:
            match = next((label(r) for r in regions[level] if contains(r["geometry"], point)), None)
            if match:
                return match
        return None

    def city_of(point):
        return next((c for c in cities if contains(c["geometry"], point)), None)

    print(f"Source file: {args.export}")
    print(f"Country: {label(country)} ({country['id']})")
    print(f"admin_level={args.city_level} areas in file: {len(candidates)}; inside {args.country}: {len(cities)}")
    for level in args.region_levels:
        print(f"Regions at admin_level={level} inside {args.country}: {len(regions[level])}")

    rep_outside = [c for c in cities if not contains(c["geometry"], representative_point(c["geometry"]))]
    no_wikidata = [c for c in cities if "wikidata" not in c["properties"]]
    no_name_en = [c for c in cities if "name:en" not in c["properties"]]
    regionless = []
    by_name = defaultdict(list)
    region_counts = Counter()
    for city in cities:
        region = region_of(representative_point(city["geometry"]))
        region_counts[region] += 1
        if region is None:
            regionless.append(city)
        by_name[city["properties"].get("name", "?")].append((city, region))

    print(f"\nMissing wikidata: {len(no_wikidata)} {[label(c) for c in no_wikidata]}")
    print(f"Missing name:en (fallback to name): {len(no_name_en)}")
    print(f"Representative point outside own shape: {len(rep_outside)} {[label(c) for c in rep_outside]}")
    print(f"Cities without a region: {len(regionless)} {[label(c) for c in regionless]}")
    print("\nCities per region:")
    for region, count in sorted(region_counts.items(), key=lambda kv: (-kv[1], str(kv[0]))):
        print(f"  {count:4d}  {region}")

    duplicates = {name: rows for name, rows in by_name.items() if len(rows) > 1}
    print(f"\nDuplicate names: {len(duplicates)}")
    for name, rows in sorted(duplicates.items()):
        print(f"  {name}: " + "; ".join(f"{c['id']} in {r}" for c, r in rows))

    if args.check:
        print("\nRequired cities:")
        for name in args.check:
            rows = by_name.get(name, [])
            detail = "; ".join(
                f"{c['id']} {c['properties'].get('wikidata', '-')} region={r} en={c['properties'].get('name:en', '-')}"
                for c, r in rows)
            status = "OK " if len(rows) == 1 else "!! "
            print(f"  {status}{name}: {len(rows)} match(es) {detail}")

    if args.locate:
        print("\nPoints resolved to a city:")
        for name in args.locate:
            matches = [p for p in points if p["properties"].get("name") == name]
            if not matches:
                print(f"  {name}: no point feature in this export")
            for point in matches:
                coords = point["geometry"]["coordinates"]
                city = city_of(coords)
                kind = point["properties"].get("place", "-")
                print(f"  {name} ({kind}, {point['id']}) -> {label(city) if city else 'NO CITY'}")


if __name__ == "__main__":
    main()
