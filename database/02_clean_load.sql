-- =============================================================================
-- 02_clean_load.sql  -  clean the staging data and fill the final tables
--
-- Data rules from the specification (section 7):
--   * fix invalid geometries
--   * remove duplicate facilities
--   * check coordinates fall inside Kasungu
-- =============================================================================

-- 1. Boundary: make the geometry valid and force MultiPolygon ---------------
INSERT INTO boundary (name, pcode, area_sqkm, geom)
SELECT name, pcode, area_sqkm,
       ST_Multi(ST_CollectionExtract(ST_MakeValid(geom), 3))
FROM staging.boundary;

-- 2. Traditional Authorities -------------------------------------------------
INSERT INTO tas (name, pcode, area_sqkm, geom)
SELECT name, pcode, area_sqkm,
       ST_Multi(ST_CollectionExtract(ST_MakeValid(geom), 3))
FROM staging.tas;

-- 3. Facilities --------------------------------------------------------------
--    Keep facilities inside Kasungu AND those within 15 km outside the border.
--    People near the border can walk to a facility in Dowa, Ntchisi, Mchinji,
--    Lilongwe or Mzimba, so ignoring those would exaggerate the problem
--    ("edge effect").
WITH src AS (
    SELECT s.*,
           -- Facility type is read from the facility name
           CASE
             WHEN name ILIKE '%hospital%'                         THEN 'Hospital'
             WHEN name ~* 'heal+th (centre|center|facility)'      THEN 'Health Centre'
             WHEN name ILIKE '%dispensary%'                       THEN 'Dispensary'
             WHEN name ILIKE '%clinic%'                           THEN 'Clinic'
             ELSE 'Other'
           END AS ftype,
           CASE
             WHEN name ~* '(mission|^st\.? |saint)'               THEN 'Mission / CHAM'
             WHEN name ~* '(private|blessings)'                   THEN 'Private'
             WHEN name ~* '(limited|battalion|refugee)'           THEN 'Other (company/army/camp)'
             ELSE 'Government (assumed)'
           END AS fown
    FROM staging.facilities s
    WHERE geom IS NOT NULL
),
ranked AS (
    -- Duplicates: same DHIS2 id, or same name (case-insensitive). Keep one.
    SELECT *, row_number() OVER (PARTITION BY lower(trim(name)) ORDER BY dhis2_uid) AS rn
    FROM src
)
INSERT INTO facilities (name, type, ownership, in_district, dhis2_uid, source, geom)
SELECT trim(r.name), r.ftype, r.fown,
       ST_Intersects(r.geom, b.geom),
       r.dhis2_uid,
       'Ministry of Health Malawi (DHIS2 facility list)',
       ST_SetSRID(ST_PointOnSurface(r.geom), 4326)
FROM ranked r
CROSS JOIN boundary b
WHERE r.rn = 1
  AND ST_DWithin(ST_Transform(r.geom, 32736), ST_Transform(b.geom, 32736), 15000);

-- Also remove facilities that sit on top of each other (< 50 m apart):
-- the same place entered twice under slightly different names.
DELETE FROM facilities a
USING facilities b
WHERE a.id > b.id
  AND ST_DWithin(ST_Transform(a.geom, 32736), ST_Transform(b.geom, 32736), 50);

-- 4. Villages / settlements: GRID3 settlement extents inside the district ---
--    GRID3 maps every settlement from building footprints, down to hamlets of
--    a few houses. Each settlement polygon was turned into one point.
INSERT INTO villages (name, place_type, buildings, grid3_code, source, geom)
SELECT NULL, s.type, coalesce(s.building_count, 0), s.mgrs_code,
       'GRID3 MWI Settlement Extents v3.0 (via HDX)',
       ST_SetSRID(s.geom, 4326)
FROM staging.settlements s
JOIN boundary b ON ST_Intersects(s.geom, b.geom)     -- point-in-polygon: inside Kasungu only
WHERE s.geom IS NOT NULL
  AND coalesce(s.building_count, 0) > 0;             -- drop empty records

--    GRID3 has no names, so each settlement is named after the nearest
--    OpenStreetMap place: "Chatoloma area" if it is within 3 km,
--    otherwise "Hamlet near Chatoloma".
UPDATE villages v
SET name = coalesce(
      (SELECT CASE WHEN ST_Distance(ST_Transform(p.geom, 32736), ST_Transform(v.geom, 32736)) <= 3000
                   THEN trim(p.name) || ' area'
                   ELSE v.place_type || ' near ' || trim(p.name) END
       FROM staging.places p
       WHERE p.name IS NOT NULL AND trim(p.name) <> ''
       ORDER BY ST_Transform(p.geom, 32736) <-> ST_Transform(v.geom, 32736)
       LIMIT 1),
      v.place_type || ' ' || v.grid3_code);

-- 5. Spatial join: which Traditional Authority is each point in? -----------
UPDATE villages v   SET ta = t.name FROM tas t WHERE ST_Intersects(v.geom, t.geom);
UPDATE facilities f SET ta = t.name FROM tas t WHERE ST_Intersects(f.geom, t.geom);
UPDATE facilities   SET ta = '(outside Kasungu)' WHERE NOT in_district;
