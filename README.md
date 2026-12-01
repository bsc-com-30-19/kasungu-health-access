# Kasungu Health Facility Accessibility Web Map

A **database-driven web application** that shows which communities in **Kasungu District, Malawi** live too far from a health facility.
All spatial analysis runs **inside PostgreSQL/PostGIS**. A small Flask API passes the results to a Leaflet web map.

> GIS group project: database-driven web application solving a spatial problem.

![Screenshot of the web map](docs/screenshots/map_overview.png)

---

## 1. The spatial problem

Many people in Kasungu walk long distances to reach care, and it is hard to see **which areas are underserved** or **where the nearest facility is**.
This is a **locational analysis** problem: we study the pattern of health facilities (supply) and settlements (demand) in space to explain who has access and who does not.

## 2. Spatial analysis methods (all in PostGIS)

| Method | What it does in this project | PostGIS function(s) | Our SQL function |
|---|---|---|---|
| **Buffer analysis** | Catchment circle of *d* km around every facility, and the merged "served area" | `ST_Buffer`, `ST_Union`, `ST_Transform` | `facility_buffers`, `catchment_area` |
| **Proximity / nearest neighbour** | Nearest facility and distance from any clicked point, and from every settlement | `<->` (index-assisted KNN), `ST_Distance` | `nearest_facility`, `village_access` |
| **Point-in-polygon / spatial join** | Counts settlements and people inside vs outside the catchments; assigns every settlement to its Traditional Authority (TA) | `ST_Intersects` | `access_stats`, `ta_stats` |
| **Underserved areas (spatial difference)** | Settlements with **no** facility within *d* km | `NOT EXISTS … ST_DWithin` | `underserved_villages` |
| *Extra:* **Maximal covering location** | Greedy search for the 5 new sites that would serve the most underserved people | `ST_DWithin`, `ST_SnapToGrid` | `best_new_sites`, `suggestion_impact` |

Distances are **straight-line (Euclidean)** in metres, calculated in **UTM zone 36S (EPSG:32736)**. Data is stored in **WGS 84 (EPSG:4326)** for the web map.

## 3. Features

| ID | Requirement | Status |
|---|---|---|
| F1 | Basemap (Light / OSM / Satellite) and district boundary | Done |
| F2 | Health facilities as markers with popups (name, type, ownership, TA) | Done |
| F3 | Villages/settlements layer (19,155 settlements) | Done |
| F4 | Layer toggle and legend | Done |
| F5 | Click the map → nearest facility, distance and walking time | Done |
| F6 | Distance slider (1–20 km) → catchment buffers | Done |
| F7 | Underserved settlements highlighted in red | Done |
| F8 | Summary panel (facilities, % served, underserved people and settlements, average distance, area covered) plus a table by TA | Done |
| F9 | Submit a report or suggested facility location → saved in the `reports` table | Done |
| F10 | Filter by facility type (Hospital, Health Centre, Dispensary, Clinic) | Done |
| F11 | Road-network service areas | Not done (out of time; see limitations) |
| F12 | Download results as CSV or GeoJSON | Done |
| Extra | "Best new sites" (maximal covering) and impact of a suggested site | Done |

## 4. Architecture

```
 Browser (Leaflet map, frontend/)
        |  HTTP GET/POST, JSON + GeoJSON
        v
 Flask API (backend/app.py)  -- validates input, calls SQL functions, no geometry in Python
        |  SQL
        v
 PostgreSQL 16 + PostGIS 3.4 (database/)  -- tables + analysis functions (04_analysis_functions.sql)
```

### Repository structure

```
kasungu-health-access/
├── README.md
├── database/
│   ├── prepare_data.sh            # step 0 (optional): cut national datasets down to Kasungu
│   ├── load_data.sh               # build the whole database (runs the SQL files below)
│   ├── 01_schema.sql              # tables, keys, spatial indexes
│   ├── 02_clean_load.sql          # cleaning: valid geometries, duplicates, clip to Kasungu, TA join
│   ├── 03_population.sql          # population estimate per settlement
│   ├── 04_analysis_functions.sql  # ALL spatial analysis (buffer, nearest, PIP, difference, sites)
│   ├── 05_checks.sql              # data-quality and consistency checks
│   ├── demo_queries.sql           # queries to run live in the video
│   └── data/                      # small Kasungu extracts (GeoJSON + CSV), ready to load
├── backend/
│   ├── app.py                     # Flask API + serves the frontend
│   ├── requirements.txt
│   └── .env.example               # copy to .env; never commit .env
├── frontend/
│   ├── index.html
│   ├── app.js
│   └── style.css
└── docs/
    ├── project_specification.pdf
    ├── API.md                     # endpoint documentation
    ├── TEAM_GUIDE.md              # how everything works + presentation script
    ├── slide.html / slide.png     # the one presentation slide
    └── screenshots/
```

## 5. Database schema

```mermaid
erDiagram
    boundary {
        int id PK
        text name
        text pcode
        numeric area_sqkm
        geometry geom "MultiPolygon 4326"
    }
    tas {
        int id PK
        text name
        text pcode UK
        numeric area_sqkm
        geometry geom "MultiPolygon 4326"
    }
    facilities {
        int id PK
        text name
        text type "Hospital | Health Centre | Dispensary | Clinic"
        text ownership
        text ta
        bool in_district
        text dhis2_uid UK
        text source
        geometry geom "Point 4326"
    }
    villages {
        int id PK
        text name
        text place_type
        text ta
        int buildings
        int population
        text grid3_code
        text source
        geometry geom "Point 4326"
    }
    reports {
        int id PK
        int facility_id FK
        text report_type
        text description
        text reporter
        timestamptz created_at
        geometry geom "Point 4326"
    }
    facilities ||--o{ reports : "is about"
    tas ||--o{ villages : "contains (spatial join)"
    tas ||--o{ facilities : "contains (spatial join)"
    boundary ||--o{ tas : "contains"
```

Every table has a primary key and a **GIST spatial index** on `geom`. Extra GIST indexes on `ST_Transform(geom, 32736)` keep the metre-based queries fast.

## 6. Setup (run it on your own computer)

### Requirements
- PostgreSQL 14+ with **PostGIS 3** (`sudo apt install postgresql postgis` on Ubuntu, or the PostGIS bundle from the Stack Builder on Windows)
- **GDAL** (`ogr2ogr`), which comes with QGIS. On Ubuntu: `sudo apt install gdal-bin`
- Python 3.10+

### Steps

```bash
git clone <this-repository-url>
cd kasungu-health-access

# 1. Settings: copy the example and put in your own PostgreSQL user/password
cp backend/.env.example backend/.env
nano backend/.env

# 2. Build the database (creates kasungu_health, loads data, runs analysis setup and checks)
cd database
./load_data.sh
cd ..

# 3. Install and start the backend (it also serves the map)
python3 -m venv .venv
source .venv/bin/activate          # Windows: .venv\Scripts\activate
pip install -r backend/requirements.txt
python backend/app.py

# 4. Open http://localhost:5000
```

On **Windows**, run `load_data.sh` from **Git Bash** or the **OSGeo4W Shell** that comes with QGIS. Or run the SQL files in order in pgAdmin after loading the GeoJSON files with ogr2ogr; see the commands inside `load_data.sh`.

`load_data.sh` ends by printing data checks. You should see 1 boundary, 28 TAs, 29 facilities in Kasungu (+21 just outside), 19,155 settlements, total population 950,234, and 0 invalid geometries.

## 7. API (summary)

All endpoints return JSON or GeoJSON. `distance` is in metres (500–50,000, default 5000). `type` is an optional comma-separated list of facility types. Full details: [docs/API.md](docs/API.md).

| Endpoint | Method | Purpose |
|---|---|---|
| `/api/boundary` | GET | District boundary |
| `/api/tas` | GET | Traditional Authority boundaries |
| `/api/facilities?type=` | GET | Facilities (optional type filter) |
| `/api/villages` | GET | All settlements with estimated population |
| `/api/nearest?lat=&lng=&k=` | GET | Nearest facility (or k nearest) and distance |
| `/api/buffers?distance=&dissolve=` | GET | Catchment buffers (one per facility, or merged) |
| `/api/underserved?distance=&format=` | GET | Settlements with no facility within the distance (`format=csv` / `download`) |
| `/api/stats?distance=` | GET | Summary counts + table by TA |
| `/api/best-sites?distance=&n=` | GET | Best new facility sites (maximal covering) |
| `/api/impact?lat=&lng=&distance=` | GET | Underserved people a new facility at a point would reach |
| `/api/village-access?distance=` | GET | CSV of every settlement with its nearest facility and distance |
| `/api/reports` | GET | List user reports |
| `/api/reports` | POST | Save a user report |

## 8. Data sources

| Dataset | Source | Used for | Limitations |
|---|---|---|---|
| Health facilities | Ministry of Health Malawi facility list (DHIS2 export) | Supply points; type read from the name | The list has 29 facilities in Kasungu. Some real facilities (especially private ones and health posts) may be missing. Ownership is partly guessed from the name. |
| Settlements | GRID3 MWI Settlement Extents v3.0 (HDX), built from building footprints | 19,155 demand points with building counts | No names; settlement polygons are reduced to one point each |
| Population | NSO Malawi 2023 projection, Kasungu = 950,234 (HDX "Subnational Population Statistics") | District total, split over settlements by building count | Assumes the same number of people per building (rural and town differences are ignored) |
| Admin boundaries | HDX Malawi Subnational Administrative Boundaries (adm2 district, adm3 TAs) | Study area, TA spatial join | – |
| Place names | OpenStreetMap populated places (HOT export via HDX) | Naming settlements ("Chatoloma area", "Hamlet near Santhe") | Names are the nearest OSM place, not official village names |

## 9. Main findings (all facility types, straight-line distance)

| Catchment distance | People within reach | People underserved | Underserved settlements |
|---|---|---|---|
| 5 km | **37.9%** | 589,991 | 13,796 of 19,155 |
| 8 km | **67.6%** | 307,810 | 7,456 |
| 10 km | **83.8%** | 154,413 | 3,707 |

- The population-weighted **average distance to the nearest facility is 6.2 km** (about 75 minutes on foot).
- Only about **15% of people live within 8 km of a hospital**.
- The most underserved TAs (at 8 km) are **TA Wimbe** (54,632 people), **STA M'nyanja** (26,136; 67% of its people), **TA Santhe**, **TA Njombwa** and **TA Lukwa**.
- The greedy site search shows that **5 new facilities** (near Lukwa, Kadifula/STA Chambwe, Kaphaizi/TA Mwase, Santhe and Chatoloma) would bring about **148,000 more people** within 8 km.

## 10. Limitations

1. **Straight-line distance** underestimates real travel distance (roads, rivers, hills). Road-network service areas (F11) are the next step.
2. **Facility list** may be incomplete, so access may be somewhat better than shown.
3. **Population per settlement is estimated** from building counts, not counted.
4. **Facility capacity** (staff, beds, opening hours) is not considered; every facility counts the same.
5. The buffer polygon is a 128-sided approximation of a circle, so the point-in-polygon count can differ from the exact `ST_DWithin` count by 1–3 settlements out of 19,155.

## 11. Team

| Role | Member | Folder |
|---|---|---|
| Data and Database Lead | Member 1: *name* | `database/` |
| Backend and API Lead | Member 2: *name* | `backend/` |
| Frontend, Documentation and Presentation Lead | Member 3: *name* | `frontend/`, `docs/` |
