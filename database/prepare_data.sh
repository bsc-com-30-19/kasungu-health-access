#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# prepare_data.sh  -  STEP 0 (run once, only if you want to rebuild the extracts)
#
# Cuts the national Malawi datasets down to a window around Kasungu District
# and writes small files into database/data/. Those small files are already
# committed to the repository, so teammates do NOT need to run this script:
# they can go straight to load_data.sh.
#
# All real cleaning (exact clipping, duplicates, facility types, population)
# happens later in SQL inside PostGIS (02_clean_load.sql), not here.
#
# Raw sources (download these first, see README "Data sources"):
#   ADMIN_DIR   HDX "Malawi - Subnational Administrative Boundaries" (shapefiles)
#   FAC_SHP     Ministry of Health / DHIS2 health facility list (shapefile)
#   GRID3_GPKG  HDX "GRID3 MWI - Settlement Extents v3.0" (GeoPackage)
#   PLACES_GPKG HDX "Populated Places of Malawi" (HOT OSM export, GeoPackage)
#               - only used to give the GRID3 settlements a nearby place name
#   NSO_CSV     HDX "Malawi - Subnational Population Statistics" adm2 2023 CSV
# -----------------------------------------------------------------------------
set -euo pipefail

ADMIN_DIR=${ADMIN_DIR:-$HOME/Pictures/qgis/data/admin}
FAC_SHP=${FAC_SHP:-$HOME/Pictures/qgis/data/facilities/Facilities/facilities.shp}
PLACES_GPKG=${PLACES_GPKG:-$HOME/kasungu-raw/places/populated_places.gpkg}
GRID3_GPKG=${GRID3_GPKG:-$HOME/kasungu-raw/grid3/GRID3_MWI_settlement_extents_v3_0.gpkg}
NSO_CSV=${NSO_CSV:-$HOME/kasungu-raw/adm2.csv}

OUT="$(cd "$(dirname "$0")" && pwd)/data"
mkdir -p "$OUT"
rm -f "$OUT"/*.geojson "$OUT"/*.csv

echo "1/6 Kasungu district boundary (adm2 pcode MW201)"
ogr2ogr -f GeoJSON "$OUT/boundary.geojson" "$ADMIN_DIR/mwi_admin2.shp" \
  -sql "SELECT adm2_name AS name, adm2_pcode AS pcode, area_sqkm FROM mwi_admin2 WHERE adm2_pcode='MW201'" \
  -lco COORDINATE_PRECISION=6

echo "2/6 Traditional Authorities (adm3) inside Kasungu"
ogr2ogr -f GeoJSON "$OUT/tas.geojson" "$ADMIN_DIR/mwi_admin3.shp" \
  -sql "SELECT adm3_name AS name, adm3_pcode AS pcode, area_sqkm FROM mwi_admin3 WHERE adm2_pcode='MW201'" \
  -lco COORDINATE_PRECISION=6

# Window = district extent plus about 22 km (0.2 degrees) on every side, so
# facilities just across the border are kept (avoids the "edge effect").
read -r XMIN YMIN XMAX YMAX < <(ogrinfo -so -al "$OUT/boundary.geojson" | \
  sed -n 's/^Extent: (\(.*\), \(.*\)) - (\(.*\), \(.*\))$/\1 \2 \3 \4/p')
WXMIN=$(echo "$XMIN - 0.2" | bc); WYMIN=$(echo "$YMIN - 0.2" | bc)
WXMAX=$(echo "$XMAX + 0.2" | bc); WYMAX=$(echo "$YMAX + 0.2" | bc)
echo "    window: $WXMIN $WYMIN $WXMAX $WYMAX"

echo "3/6 Health facilities in the window"
ogr2ogr -f GeoJSON "$OUT/facilities_source.geojson" "$FAC_SHP" \
  -spat "$WXMIN" "$WYMIN" "$WXMAX" "$WYMAX" \
  -sql "SELECT Field1 AS owner, Field2 AS zone, Field3 AS district_office, Field4 AS name, Field8 AS dhis2_uid FROM facilities" \
  -lco COORDINATE_PRECISION=6

echo "4/6 Place names (OSM populated places) in the window"
ogr2ogr -f GeoJSON "$OUT/places_source.geojson" "$PLACES_GPKG" \
  -spat "$WXMIN" "$WYMIN" "$WXMAX" "$WYMAX" \
  -where "place IN ('city','town','village','hamlet','isolated_dwelling')" \
  -select "id,name,place,population" -nlt POINT \
  -lco COORDINATE_PRECISION=6

echo "5/6 Settlements (GRID3 settlement extents) inside Kasungu, as points"
# Each settlement polygon becomes one point (a point guaranteed to lie inside
# the polygon). building_count is used later to estimate population.
GEOMCOL=$(ogrinfo -so "$GRID3_GPKG" GRID3_MWI_Settlement_Extents_v3_0 | sed -n 's/^Geometry Column = //p')
TMP=$(mktemp -d)
ogr2ogr -f GPKG "$TMP/win.gpkg" "$GRID3_GPKG" -spat "$WXMIN" "$WYMIN" "$WXMAX" "$WYMAX" -nln g3
ogr2ogr -f GeoJSON "$OUT/settlements_source.geojson" "$TMP/win.gpkg" -dialect SQLite \
  -sql "SELECT mgrs_code, type, building_count, ST_PointOnSurface($GEOMCOL) AS geom FROM g3" \
  -clipsrc "$OUT/boundary.geojson" -lco COORDINATE_PRECISION=5
rm -rf "$TMP"

echo "6/6 NSO 2023 population projection for Kasungu"
{ head -1 "$NSO_CSV" | sed 's/^\xEF\xBB\xBF//' | cut -d, -f1-11; grep ',MW201,' "$NSO_CSV" | cut -d, -f1-11; } \
  > "$OUT/nso_population_2023_kasungu.csv"

ls -la "$OUT"
echo "Done. Next: ./load_data.sh"
