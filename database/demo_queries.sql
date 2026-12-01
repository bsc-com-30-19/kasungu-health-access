-- =============================================================================
-- demo_queries.sql  -  queries to run LIVE in the video (database part, ~1:30)
--
--   psql -d kasungu_health -f demo_queries.sql
-- or copy them one by one into psql / pgAdmin / the QGIS DB Manager.
-- =============================================================================
\pset footer off

-- 1. What is in the database?
SELECT 'facilities' AS table_name, count(*) FROM facilities
UNION ALL SELECT 'villages', count(*) FROM villages
UNION ALL SELECT 'tas', count(*) FROM tas
UNION ALL SELECT 'reports', count(*) FROM reports;

-- 2. NEAREST NEIGHBOUR: the 3 nearest facilities to a point near Kasungu Boma
--    (the <-> operator uses the spatial index to find neighbours quickly)
SELECT * FROM nearest_facility(-13.03, 33.48, NULL, 3);

-- 3. The same thing written out in plain SQL (what the function does inside)
SELECT name, type,
       round(ST_Distance(ST_Transform(geom, 32736),
                         ST_Transform(ST_SetSRID(ST_MakePoint(33.48, -13.03), 4326), 32736))) AS distance_m
FROM facilities
ORDER BY ST_Transform(geom, 32736) <-> ST_Transform(ST_SetSRID(ST_MakePoint(33.48, -13.03), 4326), 32736)
LIMIT 3;

-- 4. SPATIAL DIFFERENCE: how many settlements have NO facility within 8 km?
SELECT count(*) AS underserved_settlements, sum(population) AS people
FROM villages v
WHERE NOT EXISTS (
    SELECT 1 FROM facilities f
    WHERE ST_DWithin(ST_Transform(f.geom, 32736), ST_Transform(v.geom, 32736), 8000)
);

-- 5. POINT-IN-POLYGON summary for 8 km (buffers merged, then villages tested inside/outside)
SELECT jsonb_pretty(access_stats(8000)::jsonb);

-- 6. SPATIAL JOIN by Traditional Authority: where are the underserved people?
SELECT ta, population, underserved_population, pct_underserved
FROM ta_stats(8000) LIMIT 8;

-- 7. Best 5 new sites (maximal covering) for an 8 km standard
SELECT pick, name, ta, population_covered FROM best_new_sites(8000, NULL, 5);

-- 8. Reports submitted from the web map (show this AFTER submitting one in the demo)
SELECT id, report_type, description, created_at, ST_AsText(geom) AS location
FROM reports ORDER BY created_at DESC LIMIT 5;
