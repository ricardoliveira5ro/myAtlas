# ADR-0010: Place catalogue source and mapping rules

- **Status:** Accepted for Portugal. Each further country is added by
  extending the level table below after its own audit.
- **Date:** 2026-12-17
- **Evidence:** [`data/place-import/AUDIT.md`](../../data/place-import/AUDIT.md)

## Context

Users record visits to cities. The product needs, per country, a list of
cities that:

- matches what a traveller means by "I went to Setúbal" or "I went to Ghent":
  not a district or province, and not a neighbourhood;
- has a **border shape**, so the country view can draw the country divided
  into its real cities, as Google Maps shows city borders;
- has a stable ID shared by the backend catalogue and the map.

The technical design had GeoNames as the candidate source. The audit rejected
it: GeoNames gives points, not borders, and its feature codes and populations
can't separate real towns from neighbourhoods (AUDIT.md §2). Natural Earth's
regions are too coarse. OpenStreetMap's administrative boundaries matched every
test case.

## Decision

### Source

- **OpenStreetMap**, downloaded as per-country extracts from **Geofabrik**.
- Always use the **dated** file (for example `portugal-261216.osm.pbf`) and
  verify its MD5. The date is the source release recorded in
  `catalog_imports.source_release`, e.g. `geofabrik-portugal-2026-12-16`.
- Do not use the public Overpass API or Nominatim for imports. They are meant
  for interactive use.

### What counts as a city

A city is an OSM relation with `boundary=administrative` at the country's
**city level** (table below) that:

- forms a closed shape (multipolygon), and
- has its representative point inside the country's `admin_level=2` boundary.

The second check is required: an extract also contains boundaries of
neighbouring countries that touch the border.

In most countries the city level is the **municipality**. Villages and
neighbourhoods are not catalogue entries; they lie inside exactly one city,
and the user records that city (D-011).

### Level table

| Country | City level | Region level(s), in order | Cities | Audited |
| --- | --- | --- | --- | --- |
| PT | 7 (concelho) | 6 (distrito), else 4 (região autónoma) | 308 | 2026-12-17, `portugal-261216` |

A country is imported only after it has a row here, backed by an audit
section in AUDIT.md. The region is the first enclosing boundary found at the
listed levels. It is shown next to the city name to tell duplicates apart
(Lagoa · Faro vs Lagoa · Azores).

### Fields kept per city

| Field | Rule |
| --- | --- |
| `source_name` | `osm` |
| `source_id` | relation ID, e.g. `r5401851` |
| `id` (UUID) | **UUIDv5** of `osm:<source_id>` in a fixed project namespace. The same input always gives the same UUID. |
| `wikidata_id` | the `wikidata` tag, e.g. `Q173699` (cross-reference; used to re-match if OSM replaces a relation) |
| `name_en` | `name:en` if present, otherwise `name` |
| aliases | `name`, `name:en`, `official_name` (distinct values) |
| `country_iso2` / `country_iso3` | from the country boundary |
| `region_name` | display name of the region found by the level table |
| `location` | a point guaranteed inside the shape (`ST_PointOnSurface`), never a plain centroid |

The Atlas catalogue stores **no border geometry**. Borders exist only in the
map tiles.

### One pipeline, two outputs

The import pipeline in `data/place-import/` runs **once per source release**
and writes both outputs from the same filtered data:

1. `places.csv`: the fields above, read by the Atlas import command (plan M3.3);
2. `cities.pmtiles`: city borders with `id` (the same UUID) and `name`, served
   as a static file to the web map (plan M6).

Because both outputs come from one run, their IDs and city lists always match.
Never rebuild one output without the other.

### Place type

The catalogue has one level per country, so the `CITY` / `MUNICIPALITY`
distinction in the technical design is dropped. The product calls every entry
a **city**. The `places.place_type` column is not created in Stage 3.

### Licence and attribution

- OSM data is licensed under the **Open Database License (ODbL) 1.0**.
- Every map view and public place page shows
  "© OpenStreetMap contributors" with a link to the copyright page.
- The Atlas place table and the tile file are **derivative databases**. Using
  them publicly means also offering the derivative data, or the method to
  recreate it, under ODbL. We meet this by keeping the whole pipeline
  (commands and scripts) in this repository and documenting the source
  release. If the repository is not public, `places.csv` must be made available
  on request under ODbL. This summary is not legal advice; check the ODbL text
  and OSMF guidance before opening registration (plan M10).

## Consequences

- **Real borders for every city**, from the same data Google-style maps use.
  The country view can draw the country divided into its cities.
- **Per-country work.** OSM `admin_level` numbers mean different things in each
  country (Belgium's municipalities are expected at level 8, not 7). Every new
  country needs an audit and a row in the table. Known hard cases to audit:
  cities split into several units (London's boroughs), and countries where many
  towns have no municipal government.
- **Local names.** Most cities have no `name:en` (307 of 308 in Portugal), so
  names display in their local form ("Setúbal"). Search must ignore accents and
  case.
- **ID stability.** The UUID follows the OSM relation ID. If OSM replaces a
  relation, the import sees a removed city and a new one. It retires the old
  row (visits stay valid) and can re-match by `wikidata_id`. That re-matching
  is a later improvement.
- **Larger map asset.** Worldwide city borders are far too big for one
  download. They ship as PMTiles that the browser loads per area and zoom.
- **Searching by locality name** ("Campanhã" → Porto) is deferred.
- GeoNames and the feature-code/population rules are no longer used. The
  technical design (§§1, 3, 4, 5, 7.2, 8.2, 13, 19) and the Stage 3 plan are
  updated to match.
