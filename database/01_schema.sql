-- =============================================================================
-- 01_schema.sql  -  Kasungu Health Facility Accessibility: database schema
--
-- Storage CRS : WGS 84 (EPSG:4326) for the web map (spec section 7).
-- Distances   : computed in UTM zone 36S (EPSG:32736) so results are in metres.
-- Every table has a primary key and a GIST spatial index on geom (spec 8).
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS postgis;

-- Raw files are loaded into "staging" first, cleaned, then copied into the
-- final tables in "public". Staging is rebuilt on every load.
DROP SCHEMA IF EXISTS staging CASCADE;
CREATE SCHEMA staging;

DROP TABLE IF EXISTS reports, villages, facilities, tas, boundary CASCADE;

-- District boundary --------------------------------------------------------
CREATE TABLE boundary (
    id         serial PRIMARY KEY,
    name       text NOT NULL,
    pcode      text NOT NULL,
    area_sqkm  numeric,
    geom       geometry(MultiPolygon, 4326) NOT NULL
);

-- Traditional Authorities (adm3), used to say WHERE the underserved people are
CREATE TABLE tas (
    id         serial PRIMARY KEY,
    name       text NOT NULL,
    pcode      text UNIQUE NOT NULL,
    area_sqkm  numeric,
    geom       geometry(MultiPolygon, 4326) NOT NULL
);

-- Health facilities (supply points) ----------------------------------------
CREATE TABLE facilities (
    id           serial PRIMARY KEY,
    name         text NOT NULL,
    type         text NOT NULL CHECK (type IN ('Hospital','Health Centre','Dispensary','Clinic','Other')),
    ownership    text,
    ta           text,                       -- filled by spatial join with tas
    in_district  boolean NOT NULL,           -- false = just outside Kasungu (edge effect)
    dhis2_uid    text UNIQUE,
    source       text NOT NULL,
    geom         geometry(Point, 4326) NOT NULL
);

-- Villages / settlements (demand points) -----------------------------------
CREATE TABLE villages (
    id          serial PRIMARY KEY,
    name        text,                        -- nearest OSM place name (GRID3 has no names)
    place_type  text,                        -- Built-up Area, Small Settlement Area, Hamlet
    ta          text,                        -- filled by spatial join with tas
    buildings   integer NOT NULL,            -- GRID3 building count
    population  integer,                     -- estimated, see 03_population.sql
    grid3_code  text,
    source      text NOT NULL,
    geom        geometry(Point, 4326) NOT NULL
);

-- User reports (the "write" feature, F9) -----------------------------------
CREATE TABLE reports (
    id           serial PRIMARY KEY,
    facility_id  integer REFERENCES facilities(id) ON DELETE SET NULL,
    report_type  text NOT NULL CHECK (report_type IN ('facility_problem','suggested_facility','data_error','other')),
    description  text NOT NULL CHECK (char_length(description) BETWEEN 3 AND 1000),
    reporter     text CHECK (char_length(reporter) <= 100),
    created_at   timestamptz NOT NULL DEFAULT now(),
    geom         geometry(Point, 4326) NOT NULL
);

-- Spatial indexes ----------------------------------------------------------
CREATE INDEX boundary_geom_idx   ON boundary   USING gist (geom);
CREATE INDEX tas_geom_idx        ON tas        USING gist (geom);
CREATE INDEX facilities_geom_idx ON facilities USING gist (geom);
CREATE INDEX villages_geom_idx   ON villages   USING gist (geom);
CREATE INDEX reports_geom_idx    ON reports    USING gist (geom);
-- Indexes on the projected (metre) geometry so ST_DWithin and <-> stay fast
CREATE INDEX facilities_utm_idx  ON facilities USING gist (ST_Transform(geom, 32736));
CREATE INDEX villages_utm_idx    ON villages   USING gist (ST_Transform(geom, 32736));
CREATE INDEX facilities_type_idx ON facilities (type);
