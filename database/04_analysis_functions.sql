-- =============================================================================
-- 04_analysis_functions.sql  -  ALL spatial analysis lives here, in PostGIS
--
-- The backend only calls these functions; it does no geometry itself.
-- Distances are straight-line (Euclidean) in metres, measured in
-- UTM zone 36S (EPSG:32736).
--
-- Every function takes an optional "types" filter, e.g. ARRAY['Hospital'],
-- so we can ask "who is more than 10 km from a HOSPITAL?". NULL = all types.
--
--   Method (spec 2.3)                      Function
--   -------------------------------------  ---------------------------------
--   Buffer analysis                        facility_buffers, catchment_area
--   Proximity / nearest neighbour          nearest_facility, village_access
--   Point-in-polygon / spatial join        access_stats, ta_stats
--   Underserved areas (spatial difference) underserved_villages
--   Extra: maximal covering site search    suggestion_impact, best_new_sites
-- =============================================================================

-- Small helper: does a facility pass the type filter? ------------------------
CREATE OR REPLACE FUNCTION type_ok(ftype text, types text[])
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
    SELECT types IS NULL OR ftype = ANY(types)
$$;


-- 1. PROXIMITY: nearest facility (or k nearest) to any clicked point --------
--    The <-> operator is PostGIS's index-assisted nearest-neighbour search.
CREATE OR REPLACE FUNCTION nearest_facility(
    p_lat double precision, p_lng double precision,
    types text[] DEFAULT NULL, k integer DEFAULT 1)
RETURNS TABLE (rank bigint, facility_id integer, name text, type text, ta text,
               in_district boolean, distance_m double precision,
               walk_minutes double precision, lat double precision, lng double precision)
LANGUAGE sql STABLE AS $$
    WITH p AS (SELECT ST_Transform(ST_SetSRID(ST_MakePoint(p_lng, p_lat), 4326), 32736) AS g),
    near AS (
        SELECT f.*, ST_Distance(ST_Transform(f.geom, 32736), p.g) AS d
        FROM facilities f, p
        WHERE type_ok(f.type, types)
        ORDER BY ST_Transform(f.geom, 32736) <-> p.g
        LIMIT k
    )
    SELECT row_number() OVER (ORDER BY d), id, near.name, near.type, near.ta, in_district,
           round(d::numeric, 0)::double precision,
           round((d / 5000.0 * 60)::numeric, 0)::double precision,   -- walking at 5 km/h
           ST_Y(geom), ST_X(geom)
    FROM near ORDER BY d;
$$;


-- 2. BUFFER: one catchment circle of radius distance_m around each facility -
CREATE OR REPLACE FUNCTION facility_buffers(distance_m double precision, types text[] DEFAULT NULL)
RETURNS TABLE (facility_id integer, name text, type text, geom geometry)
LANGUAGE sql STABLE AS $$
    SELECT f.id, f.name, f.type,
           ST_Transform(ST_Buffer(ST_Transform(f.geom, 32736), distance_m, 32), 4326)
    FROM facilities f
    WHERE type_ok(f.type, types);
$$;

-- 2b. BUFFER + DISSOLVE: all circles merged into one "served area" polygon --
CREATE OR REPLACE FUNCTION catchment_area(distance_m double precision, types text[] DEFAULT NULL)
RETURNS geometry LANGUAGE sql STABLE AS $$
    SELECT ST_Transform(ST_Union(ST_Buffer(ST_Transform(f.geom, 32736), distance_m, 32)), 4326)
    FROM facilities f
    WHERE type_ok(f.type, types);
$$;


-- 3. PROXIMITY for every village: nearest facility and distance -------------
CREATE OR REPLACE FUNCTION village_access(distance_m double precision, types text[] DEFAULT NULL)
RETURNS TABLE (village_id integer, name text, place_type text, ta text, population integer,
               nearest_facility_id integer, nearest_facility text, nearest_type text,
               distance_m_to_nearest double precision, served boolean, geom geometry)
LANGUAGE sql STABLE AS $$
    SELECT v.id, v.name, v.place_type, v.ta, v.population,
           n.id, n.name, n.type, round(n.d::numeric, 0)::double precision,
           coalesce(n.d <= distance_m, false),
           v.geom
    FROM villages v
    LEFT JOIN LATERAL (
        SELECT f.id, f.name, f.type,
               ST_Distance(ST_Transform(f.geom, 32736), ST_Transform(v.geom, 32736)) AS d
        FROM facilities f
        WHERE type_ok(f.type, types)
        ORDER BY ST_Transform(f.geom, 32736) <-> ST_Transform(v.geom, 32736)
        LIMIT 1
    ) n ON true;
$$;


-- 4. UNDERSERVED VILLAGES (spatial difference) ------------------------------
--    Villages for which NO facility lies within distance_m.
--    Same as: all villages MINUS the villages inside the catchment buffers.
CREATE OR REPLACE FUNCTION underserved_villages(distance_m double precision, types text[] DEFAULT NULL)
RETURNS TABLE (village_id integer, name text, place_type text, ta text, population integer,
               nearest_facility text, nearest_type text, distance_m_to_nearest double precision,
               geom geometry)
LANGUAGE sql STABLE AS $$
    SELECT a.village_id, a.name, a.place_type, a.ta, a.population,
           a.nearest_facility, a.nearest_type, a.distance_m_to_nearest, a.geom
    FROM village_access(distance_m, types) a
    WHERE NOT EXISTS (
        SELECT 1 FROM facilities f
        WHERE type_ok(f.type, types)
          AND ST_DWithin(ST_Transform(f.geom, 32736), ST_Transform(a.geom, 32736), distance_m)
    )
    ORDER BY a.population DESC;
$$;


-- 5. POINT-IN-POLYGON summary for the whole district ------------------------
--    Villages are tested against the dissolved catchment polygon
--    (ST_Intersects = point in polygon), then people are summed.
CREATE OR REPLACE FUNCTION access_stats(distance_m double precision, types text[] DEFAULT NULL)
RETURNS json LANGUAGE sql STABLE AS $$
    WITH c AS (SELECT ST_Transform(catchment_area(distance_m, types), 32736) AS g),
    b AS (SELECT ST_Transform(geom, 32736) AS g, area_sqkm FROM boundary LIMIT 1),
    v AS (
        SELECT v.population,
               coalesce(ST_Intersects(c.g, ST_Transform(v.geom, 32736)), false) AS inside
        FROM villages v, c
    ),
    acc AS (SELECT * FROM village_access(distance_m, types)),
    far AS (SELECT name, ta, distance_m_to_nearest FROM acc
            ORDER BY distance_m_to_nearest DESC NULLS FIRST LIMIT 1)
    SELECT json_build_object(
        'distance_m',               distance_m,
        'facility_types',           coalesce(types, ARRAY['All']),
        'facilities_in_district',   (SELECT count(*) FROM facilities WHERE in_district AND type_ok(type, types)),
        'facilities_near_border',   (SELECT count(*) FROM facilities WHERE NOT in_district AND type_ok(type, types)),
        'villages_total',           (SELECT count(*) FROM v),
        'villages_served',          (SELECT count(*) FROM v WHERE inside),
        'villages_underserved',     (SELECT count(*) FROM v WHERE NOT inside),
        'population_total',         (SELECT sum(population) FROM v),
        'population_served',        (SELECT coalesce(sum(population), 0) FROM v WHERE inside),
        'population_underserved',   (SELECT coalesce(sum(population), 0) FROM v WHERE NOT inside),
        'pct_population_served',    (SELECT round(100.0 * coalesce(sum(population) FILTER (WHERE inside), 0)
                                                 / nullif(sum(population), 0), 1) FROM v),
        'pct_area_covered',         (SELECT round((100 * ST_Area(ST_Intersection(c.g, b.g)) / ST_Area(b.g))::numeric, 1)
                                     FROM c, b),
        'avg_distance_m_weighted',  (SELECT round((sum(distance_m_to_nearest * population) / nullif(sum(population), 0))::numeric, 0)
                                     FROM acc),
        'farthest_village',         (SELECT name FROM far),
        'farthest_village_ta',      (SELECT ta FROM far),
        'farthest_distance_m',      (SELECT distance_m_to_nearest FROM far)
    );
$$;


-- 6. SPATIAL JOIN by Traditional Authority ----------------------------------
--    Where are the underserved people? One row per TA.
CREATE OR REPLACE FUNCTION ta_stats(distance_m double precision, types text[] DEFAULT NULL)
RETURNS TABLE (ta text, villages bigint, population bigint, facilities bigint,
               underserved_villages bigint, underserved_population bigint, pct_underserved numeric)
LANGUAGE sql STABLE AS $$
    SELECT t.name,
           count(a.village_id),
           coalesce(sum(a.population), 0),
           (SELECT count(*) FROM facilities f
             WHERE ST_Intersects(f.geom, t.geom) AND type_ok(f.type, types)),
           count(a.village_id) FILTER (WHERE NOT a.served),
           coalesce(sum(a.population) FILTER (WHERE NOT a.served), 0),
           round(100.0 * coalesce(sum(a.population) FILTER (WHERE NOT a.served), 0)
                 / nullif(sum(a.population), 0), 1)
    FROM tas t
    LEFT JOIN village_access(distance_m, types) a ON a.ta = t.name
    GROUP BY t.id, t.name, t.geom
    ORDER BY 6 DESC, 1;
$$;


-- 7. WHAT-IF: how many underserved people would a NEW facility here serve? --
CREATE OR REPLACE FUNCTION suggestion_impact(
    p_lat double precision, p_lng double precision,
    distance_m double precision, types text[] DEFAULT NULL)
RETURNS TABLE (villages_gained bigint, population_gained bigint)
LANGUAGE sql STABLE AS $$
    SELECT count(*), coalesce(sum(u.population), 0)
    FROM underserved_villages(distance_m, types) u
    WHERE ST_DWithin(ST_Transform(u.geom, 32736),
                     ST_Transform(ST_SetSRID(ST_MakePoint(p_lng, p_lat), 4326), 32736),
                     distance_m);
$$;


-- 8. BEST NEW SITES (greedy maximal covering location problem) --------------
--    Where should the next n facilities go to reach the most underserved people?
--      demand     = underserved villages, grouped into 1 km grid cells
--      candidates = centres of 2 km grid cells that contain underserved people
--    Repeat n times: pick the candidate whose circle (radius distance_m)
--    covers the most still-uncovered people, then mark those people covered.
DROP FUNCTION IF EXISTS best_new_sites(double precision, text[], integer);
CREATE OR REPLACE FUNCTION best_new_sites(
    distance_m double precision, types text[] DEFAULT NULL, n integer DEFAULT 5)
RETURNS TABLE (pick integer, name text, ta text,
               villages_covered bigint, population_covered bigint, geom geometry)
LANGUAGE plpgsql VOLATILE SET client_min_messages = warning AS $$
DECLARE
    i integer;
    best record;
BEGIN
    DROP TABLE IF EXISTS _demand, _cand;

    CREATE TEMP TABLE _demand AS                       -- 1 km demand cells
        SELECT ST_Centroid(ST_Collect(g)) AS g, sum(population) AS pop, count(*) AS nv
        FROM (SELECT ST_Transform(u.geom, 32736) AS g, u.population
              FROM underserved_villages(distance_m, types) u) x
        GROUP BY ST_SnapToGrid(g, 1000);
    CREATE INDEX ON _demand USING gist (g);

    CREATE TEMP TABLE _cand AS                         -- 2 km candidate sites
        SELECT row_number() OVER () AS id, ST_Centroid(ST_Collect(g)) AS g
        FROM _demand GROUP BY ST_SnapToGrid(g, 2000);

    FOR i IN 1..n LOOP
        SELECT c.id, c.g, sum(d.nv) AS nv, sum(d.pop) AS np
        INTO best
        FROM _cand c
        JOIN _demand d ON ST_DWithin(c.g, d.g, distance_m)
        GROUP BY c.id, c.g
        ORDER BY np DESC, c.id
        LIMIT 1;

        EXIT WHEN best IS NULL OR coalesce(best.np, 0) = 0;

        RETURN QUERY
            SELECT i,
                   (SELECT v.name FROM villages v
                    ORDER BY ST_Transform(v.geom, 32736) <-> best.g LIMIT 1),
                   (SELECT t.name FROM tas t
                    WHERE ST_Intersects(t.geom, ST_Transform(best.g, 4326)) LIMIT 1),
                   best.nv::bigint, best.np::bigint,
                   ST_Transform(best.g, 4326);

        DELETE FROM _demand d WHERE ST_DWithin(d.g, best.g, distance_m);
    END LOOP;

    DROP TABLE IF EXISTS _demand, _cand;
END;
$$;
