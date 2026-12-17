# Place catalogue audit (Stage 3, M0.4)

**Date:** 2026-12-17
**Decision record:** [ADR-0010](../../docs/adr/ADR-0010-place-catalogue-source.md)
**Scope:** Portugal. Every other country gets the same audit, and a row in the
ADR-0010 level table, before its first import.

## 1. What this audit had to answer

Can one source give us **one row per city, with a real border**, so that:

- Lisbon, Setúbal, Sintra, Porto and Vila Nova de Gaia are each one clean entry?
- a village or neighbourhood (Campanhã, Belém, a small village) belongs to
  exactly one city?
- same-named cities can be told apart?
- the map can draw each city as a shape, and the backend can store the same ID?

## 2. Sources tried and rejected

| Source | What it gives | Why rejected |
| --- | --- | --- |
| GeoNames (`PT.txt`) | One **point** per place, with feature codes and population | No borders. Neighbourhoods (Campanhã, Paranhos, Lumiar) are coded `PPL` like real towns. Real municipal seats (Cascais, Albufeira, Angra do Heroísmo) are also coded `PPL`. Population data is noisy (a small village listed at 50,000). No rule based on feature code + population gave a clean list. |
| Natural Earth admin-1 | Region shapes (PT: 20 districts/autonomous regions; BE: 11 provinces) | Too coarse. Users want to record Ghent and Setúbal, not East Flanders or the Setúbal district. |
| Natural Earth populated places | 24 cities for Portugal | Too sparse (no Sintra, Cascais, Albufeira). Some cities carry the wrong region (Setúbal under "Lisboa"). |
| **OpenStreetMap administrative boundaries** | Official municipality **borders**, one relation each | **Chosen.** See §4. |

## 3. How to reproduce

Raw downloads never go into Git; keep them in a working folder such as
`~/atlas-data/osm/`.

```bash
# 1. Download the dated extract (the "latest" URL redirects to a dated file)
curl -L --proto =https -O https://download.geofabrik.de/europe/portugal/portugal-261216.osm.pbf
curl -L --proto =https -O https://download.geofabrik.de/europe/portugal/portugal-261216.osm.pbf.md5
md5sum -c portugal-261216.osm.pbf.md5

# 2. Keep only administrative boundary relations (412 MB -> 5.2 MB)
osmium tags-filter portugal-261216.osm.pbf r/boundary=administrative -o portugal-boundaries.osm.pbf

# 3. Export as GeoJSONSeq, keeping OSM IDs
osmium export portugal-boundaries.osm.pbf -f geojsonseq --add-unique-id=type_id \
  -o portugal-boundaries.geojsonseq

# 4. Audit
python3 audit/audit_boundaries.py portugal-boundaries.geojsonseq \
  --country PT --city-level 7 --region-levels 6 4 \
  --check Lisboa Setúbal Sintra Porto "Vila Nova de Gaia" Albufeira Funchal "Ponta Delgada" Calheta Lagoa \
  --locate Cabril Campanhã Paranhos Monsanto Belém
```

Tools: `osmium-tool` 1.19 (`sudo apt install osmium-tool`), Python 3 standard
library only.

**Source version audited:** Geofabrik Portugal extract `portugal-261216`
(OSM data of 2026-12-16), MD5 verified.

## 4. Findings for Portugal

### 4.1 City level

| OSM `admin_level` | Closed shapes in the extract | Meaning in Portugal |
| --- | --- | --- |
| 2 | 6 | Portugal (1) plus territorial-water shapes (5) |
| 4 | 2 inside PT | Autonomous regions: Azores, Madeira |
| 6 | 18 inside PT | Districts |
| **7** | **308** | **Municipalities (concelhos) → our cities** |
| 8 | 3,272 | Parishes (freguesias) |

- Portugal has exactly **308 municipalities**, and level 7 has exactly 308
  closed shapes, all inside Portugal.
- All 308 have a `wikidata` ID.
- Levels 4 and 6 in the raw file also contain Spanish shapes that touch the
  border. **The import must check that each city is inside the country**, not
  only filter by level.
- Count only closed shapes (relations exported as `MultiPolygon`). Border
  *lines* carry the same `admin_level` tag; counting them gives 3,776 "level 7"
  features instead of 308.

### 4.2 Required cities

Every check passed with exactly one match:

| City | OSM relation | Wikidata | Region |
| --- | --- | --- | --- |
| Lisboa | r5400890 | Q597 | Lisbon |
| Setúbal | r5401851 | Q173699 | Setúbal |
| Sintra | r5400893 | Q190187 | Lisbon |
| Porto | r3372453 | Q36433 | Porto |
| Vila Nova de Gaia | r3382115 | Q191135 | Porto |
| Albufeira | r5404101 | Q373813 | Faro |
| Funchal | r8421413 | Q25444 | Madeira |
| Ponta Delgada | r7540361 | Q208149 | Azores |

Porto and Vila Nova de Gaia are separate cities, as they should be. Sintra the
town and Sintra the municipality are no longer two entries: the municipality
is the city.

### 4.3 Villages and neighbourhoods resolve to one city

Points from the same extract, located inside the city shapes:

| Point | OSM type | Resolves to |
| --- | --- | --- |
| Campanhã | suburb | Porto |
| Paranhos | suburb | Porto |
| Belém | village | Lisbon |
| Monsanto | town | Idanha-a-Nova |
| Monsanto | village | Alcanena |
| Cabril (×3) | village | Castro Daire, Pampilhosa da Serra, Montalegre |

This satisfies D-011: a user who visited a small locality records the city
that contains it. Searching by those locality names (aliases) is a later
improvement, not a Stage 3 requirement.

### 4.4 Regions (shown in search results)

- The 18 mainland districts are at level 6. **Azores and Madeira have no
  district**: they are level-4 autonomous regions. The region rule is therefore
  "level 6, else level 4". With that fallback, every city has a region.
- Cities per region range from 10 (Viana do Castelo) to 24 (Viseu).

### 4.5 Duplicate names

Only two names repeat, and the region tells them apart:

| Name | Entries |
| --- | --- |
| Calheta | Madeira (r8421420), Azores (r7430843) |
| Lagoa | Faro (r5404103), Azores (r7540360) |

Search results must always show the region and country next to the name.

### 4.6 Names

- **307 of 308 cities have no `name:en`**; only Lisbon does. The display name
  is `name:en` when present, otherwise `name` ("Setúbal", "Vila Nova de Gaia").
  Search must ignore accents and case, so "setubal" finds "Setúbal".
- Search should match both forms where both exist ("Lisbon" and "Lisboa").

### 4.7 Representative point

The centroid of **Peso da Régua** falls outside its own shape (the shape is
concave). The import must compute the stored point with a method that is
always inside the shape (PostGIS `ST_PointOnSurface`), not a plain centroid.

## 5. Decisions taken from this audit

Recorded in ADR-0010:

- Source: OpenStreetMap via dated Geofabrik extracts.
- Portugal: city = `admin_level` 7; region = level 6, else level 4.
- One pipeline produces both the catalogue CSV and the map tiles, with the
  same IDs.
- Display name: `name:en`, else `name`.

## 6. Open items

- Every additional country needs this audit before import. Known risks to look
  for: cities split into several units (London's boroughs), and countries where
  many towns have no municipal government (parts of the US).
- Locality names as search aliases (Campanhã → Porto) are deferred.
