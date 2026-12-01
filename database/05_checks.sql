-- =============================================================================
-- 05_checks.sql  -  quick data-quality and consistency checks (run by load_data.sh)
-- =============================================================================
\pset footer off
\echo '--- Row counts'
SELECT (SELECT count(*) FROM boundary)                          AS boundary,
       (SELECT count(*) FROM tas)                               AS tas,
       (SELECT count(*) FROM facilities WHERE in_district)      AS facilities_in_kasungu,
       (SELECT count(*) FROM facilities WHERE NOT in_district)  AS facilities_near_border,
       (SELECT count(*) FROM villages)                          AS villages,
       (SELECT sum(population) FROM villages)                   AS population;

\echo '--- Facilities in Kasungu by type'
SELECT type, count(*) FROM facilities WHERE in_district GROUP BY type ORDER BY 2 DESC;

\echo '--- Invalid geometries (should all be 0)'
SELECT (SELECT count(*) FROM boundary   WHERE NOT ST_IsValid(geom)) AS boundary,
       (SELECT count(*) FROM tas        WHERE NOT ST_IsValid(geom)) AS tas,
       (SELECT count(*) FROM facilities WHERE NOT ST_IsValid(geom)) AS facilities,
       (SELECT count(*) FROM villages   WHERE NOT ST_IsValid(geom)) AS villages;

\echo '--- Villages outside Kasungu or without a TA (should be 0)'
SELECT count(*) AS villages_outside FROM villages v, boundary b WHERE NOT ST_Intersects(v.geom, b.geom);
SELECT count(*) AS villages_without_ta FROM villages WHERE ta IS NULL;

\echo '--- Consistency: spatial difference (ST_DWithin) vs point-in-polygon'
\echo '    (a difference of a few villages is expected: the buffer circle is stored as a'
\echo '     128-sided polygon, so points exactly on the edge can fall just outside it)'
SELECT d AS distance_m,
       (SELECT count(*) FROM underserved_villages(d))                 AS underserved_by_dwithin,
       (access_stats(d) ->> 'villages_underserved')::int              AS underserved_by_point_in_polygon
FROM unnest(ARRAY[5000, 8000, 10000]) d;
