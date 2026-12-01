"""
Kasungu Health Facility Accessibility - backend API (Flask)

The API is a thin layer: it checks the inputs, calls the PostGIS analysis
functions defined in database/04_analysis_functions.sql, and returns GeoJSON
or JSON. No spatial calculation is done in Python.

It also serves the frontend (../frontend), so one command runs everything:

    python app.py      ->  open http://localhost:5000
"""
import csv
import io
import json
import os
from pathlib import Path

import psycopg2
import psycopg2.extras
import psycopg2.pool
from dotenv import load_dotenv
from flask import Flask, Response, jsonify, request, send_from_directory

BASE_DIR = Path(__file__).resolve().parent
FRONTEND_DIR = BASE_DIR.parent / "frontend"
load_dotenv(BASE_DIR / ".env")

app = Flask(__name__, static_folder=None)

# --- Database connection ----------------------------------------------------
# Uses DATABASE_URL if set, otherwise the standard PG* variables from .env.
pool = psycopg2.pool.SimpleConnectionPool(
    1, 10, os.environ.get("DATABASE_URL") or "dbname=" + os.environ.get("PGDATABASE", "kasungu_health")
)


def query(sql, params=None, one=False, commit=False):
    """Run SQL and return rows as dictionaries."""
    conn = pool.getconn()
    try:
        with conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
            cur.execute(sql, params)
            rows = cur.fetchall() if cur.description else []
        if commit:
            conn.commit()
        else:
            conn.rollback()  # read-only request: end the transaction
        return (rows[0] if rows else None) if one else rows
    except Exception:
        conn.rollback()
        raise
    finally:
        pool.putconn(conn)


def feature_collection(inner_sql, params=None, precision=6):
    """Wrap any SELECT that has a 'geom' column into a GeoJSON FeatureCollection.
    ST_AsGeoJSON(row) turns every other column into a property."""
    sql = f"""
        SELECT json_build_object(
            'type', 'FeatureCollection',
            'features', coalesce(json_agg(ST_AsGeoJSON(t.*, 'geom', {int(precision)})::json), '[]'::json)
        ) AS fc
        FROM ({inner_sql}) t
    """
    return query(sql, params, one=True)["fc"]


# --- Input validation -------------------------------------------------------
FACILITY_TYPES = ["Hospital", "Health Centre", "Dispensary", "Clinic", "Other"]
REPORT_TYPES = ["facility_problem", "suggested_facility", "data_error", "other"]
# Rough box around Kasungu plus a margin; points outside are rejected.
LAT_MIN, LAT_MAX, LNG_MIN, LNG_MAX = -14.2, -11.8, 32.3, 34.6


class BadRequest(Exception):
    pass


@app.errorhandler(BadRequest)
def bad_request(err):
    return jsonify(error=str(err)), 400


@app.errorhandler(psycopg2.Error)
def db_error(err):
    app.logger.exception("Database error")
    return jsonify(error="Database error. Is PostgreSQL running and the data loaded?"), 500


def get_float(name, lo, hi, default=None, source=None):
    source = source if source is not None else request.args
    raw = source.get(name, default)
    if raw is None or raw == "":
        raise BadRequest(f"'{name}' is required")
    try:
        value = float(raw)
    except (TypeError, ValueError):
        raise BadRequest(f"'{name}' must be a number")
    if not (lo <= value <= hi):
        raise BadRequest(f"'{name}' must be between {lo} and {hi}")
    return value


def get_distance():
    # 500 m to 50 km; default 5 km (spec section 17)
    return get_float("distance", 500, 50000, default=5000)


def get_types():
    """?type=Hospital,Health Centre  ->  ['Hospital','Health Centre'];  missing -> None (all)."""
    raw = request.args.get("type", "").strip()
    if not raw or raw.lower() == "all":
        return None
    types = [t.strip() for t in raw.split(",") if t.strip()]
    bad = [t for t in types if t not in FACILITY_TYPES]
    if bad:
        raise BadRequest(f"Unknown facility type(s): {bad}. Use: {FACILITY_TYPES}")
    return types


def get_lat_lng(source=None):
    lat = get_float("lat", LAT_MIN, LAT_MAX, source=source)
    lng = get_float("lng", LNG_MIN, LNG_MAX, source=source)
    return lat, lng


def as_csv(rows, filename):
    buf = io.StringIO()
    if rows:
        writer = csv.DictWriter(buf, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    return Response(buf.getvalue(), mimetype="text/csv",
                    headers={"Content-Disposition": f"attachment; filename={filename}"})


def as_download(data, filename):
    return Response(json.dumps(data), mimetype="application/geo+json",
                    headers={"Content-Disposition": f"attachment; filename={filename}"})


# --- API: layers ------------------------------------------------------------
@app.get("/api/boundary")
def boundary():
    return jsonify(feature_collection(
        "SELECT id, name, pcode, area_sqkm, ST_SimplifyPreserveTopology(geom, 0.0005) AS geom FROM boundary"))


@app.get("/api/tas")
def tas():
    return jsonify(feature_collection(
        "SELECT id, name, pcode, area_sqkm, ST_SimplifyPreserveTopology(geom, 0.001) AS geom FROM tas"))


@app.get("/api/facilities")
def facilities():
    types = get_types()
    return jsonify(feature_collection(
        """SELECT id, name, type, ownership, ta, in_district, source, geom
           FROM facilities WHERE type_ok(type, %s::text[]) ORDER BY name""", [types]))


@app.get("/api/villages")
def villages():
    return jsonify(feature_collection(
        "SELECT id, name, place_type, ta, population, geom FROM villages", precision=5))


# --- API: analysis ----------------------------------------------------------
@app.get("/api/nearest")
def nearest():
    lat, lng = get_lat_lng()
    types = get_types()
    k = int(get_float("k", 1, 10, default=1))
    rows = query("SELECT * FROM nearest_facility(%s, %s, %s::text[], %s)", [lat, lng, types, k])
    if not rows:
        raise BadRequest("No facility matches the selected types")
    return jsonify(point={"lat": lat, "lng": lng}, nearest=rows[0], results=rows)


@app.get("/api/buffers")
def buffers():
    d, types = get_distance(), get_types()
    if request.args.get("dissolve", "").lower() in ("1", "true", "yes"):
        return jsonify(feature_collection(
            "SELECT %s AS distance_m, catchment_area(%s, %s::text[]) AS geom", [d, d, types]))
    return jsonify(feature_collection(
        "SELECT facility_id, name, type, %s AS distance_m, geom FROM facility_buffers(%s, %s::text[])",
        [d, d, types]))


@app.get("/api/underserved")
def underserved():
    d, types = get_distance(), get_types()
    fmt = request.args.get("format", "geojson").lower()
    inner = """SELECT village_id, name, ta, population, nearest_facility, nearest_type,
                      distance_m_to_nearest, geom
               FROM underserved_villages(%s, %s::text[])"""
    if fmt == "csv":
        rows = query("""SELECT village_id, name, place_type, ta, population, nearest_facility,
                               nearest_type, distance_m_to_nearest,
                               round(ST_Y(geom)::numeric, 6) AS lat, round(ST_X(geom)::numeric, 6) AS lng
                        FROM underserved_villages(%s, %s::text[])""", [d, types])
        return as_csv(rows, f"underserved_villages_{int(d)}m.csv")
    data = feature_collection(inner, [d, types], precision=5)
    if fmt == "download":
        return as_download(data, f"underserved_villages_{int(d)}m.geojson")
    return jsonify(data)


@app.get("/api/village-access")
def village_access():
    d, types = get_distance(), get_types()
    rows = query("""SELECT village_id, name, place_type, ta, population, nearest_facility,
                           nearest_type, distance_m_to_nearest, served,
                           round(ST_Y(geom)::numeric, 6) AS lat, round(ST_X(geom)::numeric, 6) AS lng
                    FROM village_access(%s, %s::text[]) ORDER BY distance_m_to_nearest DESC""", [d, types])
    return as_csv(rows, f"village_access_{int(d)}m.csv")


@app.get("/api/stats")
def stats():
    d, types = get_distance(), get_types()
    summary = query("SELECT access_stats(%s, %s::text[]) AS s", [d, types], one=True)["s"]
    by_ta = query("""SELECT ta, villages, population, facilities, underserved_villages,
                            underserved_population, pct_underserved::float AS pct_underserved
                     FROM ta_stats(%s, %s::text[])""", [d, types])
    return jsonify(summary=summary, by_ta=by_ta)


@app.get("/api/best-sites")
def best_sites():
    d, types = get_distance(), get_types()
    n = int(get_float("n", 1, 10, default=5))
    rows = query("""SELECT pick, name, ta, villages_covered, population_covered,
                           ST_Y(geom) AS lat, ST_X(geom) AS lng
                    FROM best_new_sites(%s, %s::text[], %s)""", [d, types, n], commit=True)
    return jsonify(distance_m=d, sites=rows)


@app.get("/api/impact")
def impact():
    lat, lng = get_lat_lng()
    d, types = get_distance(), get_types()
    row = query("SELECT * FROM suggestion_impact(%s, %s, %s, %s::text[])", [lat, lng, d, types], one=True)
    return jsonify(distance_m=d, **row)


# --- API: user reports (the write feature) ----------------------------------
@app.get("/api/reports")
def list_reports():
    return jsonify(feature_collection(
        """SELECT r.id, r.report_type, r.description, r.reporter, r.facility_id,
                  f.name AS facility_name, to_char(r.created_at, 'YYYY-MM-DD HH24:MI') AS created_at, r.geom
           FROM reports r LEFT JOIN facilities f ON f.id = r.facility_id
           ORDER BY r.created_at DESC"""))


@app.post("/api/reports")
def create_report():
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        raise BadRequest("Send the report as JSON")
    lat, lng = get_lat_lng(source=body)
    report_type = body.get("report_type")
    if report_type not in REPORT_TYPES:
        raise BadRequest(f"'report_type' must be one of {REPORT_TYPES}")
    description = (body.get("description") or "").strip()
    if not 3 <= len(description) <= 1000:
        raise BadRequest("'description' must be 3 to 1000 characters")
    reporter = (body.get("reporter") or "").strip()[:100] or None
    facility_id = body.get("facility_id")
    if facility_id in ("", None):
        facility_id = None
    else:
        try:
            facility_id = int(facility_id)
        except (TypeError, ValueError):
            raise BadRequest("'facility_id' must be a number")
        if not query("SELECT 1 FROM facilities WHERE id = %s", [facility_id]):
            raise BadRequest("'facility_id' does not exist")

    row = query(
        """INSERT INTO reports (facility_id, report_type, description, reporter, geom)
           VALUES (%s, %s, %s, %s, ST_SetSRID(ST_MakePoint(%s, %s), 4326))
           RETURNING id, report_type, description, reporter, facility_id,
                     to_char(created_at, 'YYYY-MM-DD HH24:MI') AS created_at""",
        [facility_id, report_type, description, reporter, lng, lat], one=True, commit=True)
    return jsonify(report=row), 201


@app.get("/api/health")
def health():
    row = query("""SELECT (SELECT count(*) FROM facilities) AS facilities,
                          (SELECT count(*) FROM villages) AS villages,
                          postgis_lib_version() AS postgis""", one=True)
    return jsonify(status="ok", **row)


# --- Frontend ---------------------------------------------------------------
@app.get("/")
def index():
    return send_from_directory(FRONTEND_DIR, "index.html")


@app.get("/<path:path>")
def static_files(path):
    return send_from_directory(FRONTEND_DIR, path)


if __name__ == "__main__":
    port = int(os.environ.get("PORT", 5000))
    app.run(host="0.0.0.0", port=port, debug=os.environ.get("FLASK_DEBUG") == "1")
