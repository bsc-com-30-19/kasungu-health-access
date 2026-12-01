-- =============================================================================
-- 03_population.sql  -  estimate the population of every village
--
-- No dataset gives population per village in Malawi. The NSO only publishes
-- district totals (Kasungu 2023 projection: 950,234 people). We spread that
-- total over the settlements in proportion to their number of buildings
-- (a simple "dasymetric" estimate, spec section 15):
--
--     village population = district total x (village buildings / all buildings)
--
-- Rounding uses the "largest remainder" method so the villages add up to
-- exactly 950,234.
-- Assumption: every building houses about the same number of people. This is
-- an estimate and is listed as a limitation in the presentation.
-- =============================================================================

WITH t AS (
    SELECT (SELECT total_2023 FROM staging.nso_population)::numeric AS people,
           (SELECT sum(buildings) FROM villages)::numeric           AS buildings
),
share AS (
    SELECT v.id, v.buildings * t.people / t.buildings AS exact FROM villages v, t
),
ranked AS (
    SELECT id, floor(exact) AS base,
           row_number() OVER (ORDER BY exact - floor(exact) DESC, id) AS r
    FROM share
),
leftover AS (
    SELECT (SELECT people FROM t) - sum(base) AS k FROM ranked
)
UPDATE villages v
SET population = r.base + CASE WHEN r.r <= l.k THEN 1 ELSE 0 END
FROM ranked r, leftover l
WHERE v.id = r.id;
