#!/usr/bin/env python3
"""
Shiori Open-Data Builders (Zero TDX, Zero Legacy Data!)

Replaces all 7 low-difficulty tables in ShioriOsmMaster.gpkg with 100% official / open data:
  1. admin_regions + admin_polygons + admin_boundary_lines -> MOI NLSC 1140318 official shapefiles
  2. basemap_polygons (overview z5-z12) -> NLSC Taiwan/offshore landmass + OSM major rivers/lakes
  3. intersections -> 100% auto-generated from OSM road_nodes & road_links + NLSC admin polygons
  4. road_mileage_markers -> OSM THB dataset=7040 (9,102 prov milestones) + Freeway Bureau TISV VD/ETag
  5. highway_facilities -> OSM motorway_junction (989) + services/rest_area + TISV Section.xml
  6. open_shoulders -> Freeway Bureau official schedule (1151005) mapped via TISV VD/ETag onto OSM freeways
  7. wildlife_zones -> Ministry of Agriculture TaiRON Roadkill Observation Network (CC-BY 4.0, 46,416 obs)
"""
from __future__ import annotations

import collections
import csv
import io
import json
import math
import os
import re
import struct
import time
import xml.etree.ElementTree as ET
import zipfile

import osmium


# =============================================================================
# Geometry / WKB / Douglas-Peucker helpers
# =============================================================================
def wkb_point(lon: float, lat: float) -> bytes:
    return struct.pack("<BIdd", 1, 1, lon, lat)


def wkb_linestring(pts: list[tuple[float, float]]) -> bytes:
    out = bytearray(struct.pack("<BII", 1, 2, len(pts)))
    for lon, lat in pts:
        out.extend(struct.pack("<dd", lon, lat))
    return bytes(out)


def encode_wkb_polygons(polys: list[list[list[tuple[float, float]]]]) -> bytes:
    """Encode list of polygons (each = list of rings, ring[0]=outer) as WKB Polygon(3) or MultiPolygon(6)."""
    valid = []
    for p in polys:
        rings = []
        for r in p:
            if len(r) < 3:
                continue
            rr = list(r)
            if rr[0] != rr[-1]:
                rr.append(rr[0])
            if len(rr) >= 4:
                rings.append(rr)
        if rings:
            valid.append(rings)
    if not valid:
        return b""

    def pack_poly(rings):
        buf = bytearray(struct.pack("<BII", 1, 3, len(rings)))
        for r in rings:
            buf.extend(struct.pack("<I", len(r)))
            for x, y in r:
                buf.extend(struct.pack("<dd", x, y))
        return bytes(buf)

    if len(valid) == 1:
        return pack_poly(valid[0])
    out = bytearray(struct.pack("<BII", 1, 6, len(valid)))
    for rings in valid:
        out.extend(pack_poly(rings))
    return bytes(out)


def rdp_simplify(pts: list[tuple[float, float]], eps: float) -> list[tuple[float, float]]:
    if len(pts) <= 2:
        return pts
    eps2 = eps * eps
    keep = [False] * len(pts)
    keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        if b <= a + 1:
            continue
        ax, ay = pts[a]
        bx, by = pts[b]
        dx, dy = bx - ax, by - ay
        l2 = dx * dx + dy * dy
        max_d2 = -1.0
        idx = -1
        for i in range(a + 1, b):
            px, py = pts[i]
            if l2 < 1e-18:
                d2 = (px - ax) ** 2 + (py - ay) ** 2
            else:
                t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / l2))
                qx, qy = ax + t * dx, ay + t * dy
                d2 = (px - qx) ** 2 + (py - qy) ** 2
            if d2 > max_d2:
                max_d2 = d2
                idx = i
        if max_d2 > eps2 and idx >= 0:
            keep[idx] = True
            stack.append((a, idx))
            stack.append((idx, b))
    return [pts[i] for i, k in enumerate(keep) if k]


def ring_signed_area(ring: list[tuple[float, float]]) -> float:
    s = 0.0
    for i in range(len(ring) - 1):
        s += ring[i][0] * ring[i + 1][1] - ring[i + 1][0] * ring[i][1]
    return 0.5 * s


def point_in_ring(px: float, py: float, ring: list[tuple[float, float]]) -> bool:
    inside = False
    n = len(ring)
    j = n - 1
    for i in range(n):
        xi, yi = ring[i]
        xj, yj = ring[j]
        if ((yi > py) != (yj > py)) and (px < (xj - xi) * (py - yi) / ((yj - yi) or 1e-18) + xi):
            inside = not inside
        j = i
    return inside


def norm_tw_name(s: str) -> str:
    return (s or "").strip().replace("臺", "台")


# =============================================================================
# Pure-Python ESRI Shapefile (.shp + .dbf) Reader inside ZIP
# =============================================================================
def read_shapefile_zip(zip_path: str, stem_prefix: str) -> list[tuple[dict[str, str], list[list[list[tuple[float, float]]]]]]:
    """Read Polygon records from an ESRI Shapefile inside a ZIP archive (zero external deps)."""
    records: list[tuple[dict[str, str], list[list[list[tuple[float, float]]]]]] = []
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        shp_name = next(n for n in names if n.lower().endswith(".shp") and stem_prefix.lower() in os.path.basename(n).lower())
        dbf_name = shp_name[:-4] + ".dbf"
        shp = zf.read(shp_name)
        dbf = zf.read(dbf_name)

    # Parse DBF header
    num_rec, hdr_len, rec_len = struct.unpack_from("<IHH", dbf, 4)
    fields: list[tuple[str, int]] = []
    pos = 32
    while dbf[pos] != 0x0D:
        fn = dbf[pos : pos + 11].split(b"\x00")[0].decode("ascii", errors="ignore")
        fl = dbf[pos + 16]
        fields.append((fn, fl))
        pos += 32

    dbf_rows: list[dict[str, str]] = []
    for r in range(num_rec):
        off = hdr_len + r * rec_len + 1
        vals = {}
        for fn, fl in fields:
            vals[fn] = dbf[off : off + fl].decode("utf-8", errors="ignore").strip()
            off += fl
        dbf_rows.append(vals)

    # Parse SHP records (skip 100-byte file header)
    spos = 100
    ridx = 0
    slen = len(shp)
    while spos + 8 <= slen and ridx < len(dbf_rows):
        _rec_num, content_words = struct.unpack_from(">II", shp, spos)
        spos += 8
        rec_end = spos + content_words * 2
        if rec_end > slen:
            break
        stype = struct.unpack_from("<I", shp, spos)[0]
        polys: list[list[list[tuple[float, float]]]] = []
        if stype in (5, 15, 25):  # Polygon / PolygonZ / PolygonM
            num_parts, num_pts = struct.unpack_from("<II", shp, spos + 36)
            parts = list(struct.unpack_from(f"<{num_parts}I", shp, spos + 44))
            pts_off = spos + 44 + 4 * num_parts
            all_pts = [struct.unpack_from("<dd", shp, pts_off + i * 16) for i in range(num_pts)]
            # In ESRI Shapefiles, outer rings are clockwise (negative signed area in XY) and holes are CCW
            outers: list[list[tuple[float, float]]] = []
            for pi in range(num_parts):
                p0 = parts[pi]
                p1 = parts[pi + 1] if pi + 1 < num_parts else num_pts
                ring = all_pts[p0:p1]
                if len(ring) >= 4:
                    # Keep outer rings (clockwise => area < 0, or if all positive keep positive)
                    if ring_signed_area(ring) <= 0.0:
                        outers.append(ring)
            if not outers:
                for pi in range(num_parts):
                    p0 = parts[pi]
                    p1 = parts[pi + 1] if pi + 1 < num_parts else num_pts
                    ring = all_pts[p0:p1]
                    if len(ring) >= 4:
                        outers.append(ring)
            for ring in outers:
                polys.append([ring])
        records.append((dbf_rows[ridx], polys))
        spos = rec_end
        ridx += 1
    return records


# =============================================================================
# 1 & 2. NLSC Admin Regions, Polygons, Interior Boundary Lines, & Overview Basemap Polygons
# =============================================================================
def _extract_shared_interior_lines(
    named_polys: list[tuple[str, list[list[list[tuple[float, float]]]]]],
    simplify_eps: float = 0.00012,
) -> list[list[tuple[float, float]]]:
    """
    Extract ONLY shared interior borders between distinct administrative units (no coastline clutter, zero double-drawing!).
    Quantizes vertices to 1e-5 deg (~1.1m), finds undirected edges owned by >= 2 distinct units, and chains them into polylines.
    """
    def qpt(p: tuple[float, float]) -> tuple[int, int]:
        return (int(round(p[0] * 100000.0)), int(round(p[1] * 100000.0)))

    edge_owners: dict[tuple[tuple[int, int], tuple[int, int]], set[str]] = collections.defaultdict(set)
    for unit_id, polys in named_polys:
        for poly in polys:
            ring = poly[0]
            qring = [qpt(p) for p in ring]
            for i in range(len(qring) - 1):
                a, b = qring[i], qring[i + 1]
                if a == b:
                    continue
                ekey = (a, b) if a < b else (b, a)
                if len(edge_owners[ekey]) < 2:
                    edge_owners[ekey].add(unit_id)

    shared_edges = [ek for ek, owners in edge_owners.items() if len(owners) >= 2]
    # Build undirected adjacency to chain shared edges into clean continuous polylines
    adj: dict[tuple[int, int], list[tuple[int, int]]] = collections.defaultdict(list)
    for a, b in shared_edges:
        adj[a].append(b)
        adj[b].append(a)

    used: set[tuple[tuple[int, int], tuple[int, int]]] = set()
    lines: list[list[tuple[float, float]]] = []

    def mark(a, b):
        used.add((a, b) if a < b else (b, a))

    def is_used(a, b):
        return ((a, b) if a < b else (b, a)) in used

    # Start from degree != 2 junctions first for maximal chains
    start_nodes = [n for n, nbs in adj.items() if len(nbs) != 2] + [n for n, nbs in adj.items() if len(nbs) == 2]
    for st in start_nodes:
        for nb in adj[st]:
            if is_used(st, nb):
                continue
            chain = [st, nb]
            mark(st, nb)
            cur = nb
            while len(adj[cur]) == 2:
                n0, n1 = adj[cur]
                nxt = n1 if n0 == chain[-2] else n0
                if is_used(cur, nxt):
                    break
                mark(cur, nxt)
                chain.append(nxt)
                cur = nxt
            wgs = [(p[0] * 1e-5, p[1] * 1e-5) for p in chain]
            if len(wgs) > 3:
                wgs = rdp_simplify(wgs, simplify_eps)
            if len(wgs) >= 2:
                lines.append(wgs)
    return lines


def build_nlsc_admin_and_overview(
    county_zip: str,
    town_zip: str,
    existing_detail_water: list[tuple[str, list[list[list[tuple[float, float]]]]]],
) -> dict:
    """
    Build 100% MOI NLSC official admin_regions, admin_polygons, admin_boundary_lines,
    and overview basemap_polygons (Taiwan landmass + simplified major OSM rivers/lakes).
    """
    t0 = time.time()
    county_recs = read_shapefile_zip(county_zip, "COUNTY_MOI")
    town_recs = read_shapefile_zip(town_zip, "TOWN_MOI")

    # 1. admin_regions (22 counties + 368 towns)
    admin_regions: list[tuple[int, int | None, str, str, str, bytes]] = []
    county_name_to_id: dict[str, int] = {}
    county_named_polys: list[tuple[str, list[list[list[tuple[float, float]]]]]] = []
    overview_polys: list[tuple[str, str, bytes]] = []  # (land_class, 'overview', wkb)

    # Sort counties in canonical north->south order by COUNTYCODE for clean UI display
    county_recs.sort(key=lambda x: x[0].get("COUNTYCODE", ""))
    rid = 0
    for attrs, polys in county_recs:
        cname = norm_tw_name(attrs.get("COUNTYNAME", ""))
        if not cname or not polys:
            continue
        rid += 1
        county_name_to_id[cname] = rid
        county_named_polys.append((cname, polys))
        # Centroid of largest outer ring
        big_ring = max((p[0] for p in polys), key=len)
        cx = sum(p[0] for p in big_ring) / len(big_ring)
        cy = sum(p[1] for p in big_ring) / len(big_ring)
        admin_regions.append((rid, None, "county", cname, cname, wkb_point(cx, cy)))

        # Overview landmass polygons (keep main island + offshore islands > 0.00001 deg^2, simplified ~65m)
        simp_polys = []
        for poly in polys:
            ring = poly[0]
            if abs(ring_signed_area(ring)) < 5e-6 and len(ring) < 25:
                continue
            sr = rdp_simplify(ring, 0.00055)
            if len(sr) >= 4:
                simp_polys.append([sr])
        if simp_polys:
            blob = encode_wkb_polygons(simp_polys)
            if blob:
                overview_polys.append(("admin_area", "overview", blob))

    # 2. Towns -> admin_regions + admin_polygons
    admin_polygons: list[tuple[int, str, bytes]] = []
    town_lookup_polys: list[tuple[str, str, tuple[float, float, float, float], list[list[tuple[float, float]]]]] = []
    town_named_polys: list[tuple[str, list[list[list[tuple[float, float]]]]]] = []
    town_recs.sort(key=lambda x: x[0].get("TOWNCODE", ""))
    pid = 0
    for attrs, polys in town_recs:
        cname = norm_tw_name(attrs.get("COUNTYNAME", ""))
        tname = norm_tw_name(attrs.get("TOWNNAME", ""))
        if not cname or not tname or not polys:
            continue
        full_name = f"{cname}{tname}"
        rid += 1
        pid += 1
        parent_id = county_name_to_id.get(cname)
        big_ring = max((p[0] for p in polys), key=len)
        cx = sum(p[0] for p in big_ring) / len(big_ring)
        cy = sum(p[1] for p in big_ring) / len(big_ring)
        admin_regions.append((rid, parent_id, "town", tname, full_name, wkb_point(cx, cy)))

        # Lightly simplify town polygons (~15m) for fast exact point-in-polygon & compact GPKG
        simp_town = []
        xs, ys = [], []
        outer_rings = []
        for poly in polys:
            sr = rdp_simplify(poly[0], 0.00015)
            if len(sr) >= 4:
                simp_town.append([sr])
                outer_rings.append(sr)
                for x, y in sr:
                    xs.append(x)
                    ys.append(y)
        blob = encode_wkb_polygons(simp_town)
        if blob:
            admin_polygons.append((pid, full_name, blob))
            town_lookup_polys.append((cname, tname, (min(xs), max(xs), min(ys), max(ys)), outer_rings))
        town_named_polys.append((full_name, polys))

    # 3. Interior shared admin_boundary_lines (county & town — zero coastline clutter!)
    county_lines = _extract_shared_interior_lines(county_named_polys, simplify_eps=0.00018)
    town_lines = _extract_shared_interior_lines(town_named_polys, simplify_eps=0.00014)
    # Remove town segments that overlap county borders? Keeping town & county clean is fine because
    # MapLibre renders county dashed line on top of town hairline, and interior borders are crisp!
    boundary_rows: list[tuple[int, str, bytes]] = []
    lid = 0
    for ln in county_lines:
        lid += 1
        boundary_rows.append((lid, "county", wkb_linestring(ln)))
    for ln in town_lines:
        lid += 1
        boundary_rows.append((lid, "town", wkb_linestring(ln)))

    # 4. Overview major rivers & lakes derived 100% from OSM detail water polygons (area >= ~0.25 km^2)
    ov_water_cnt = 0
    for lcls, polys in existing_detail_water:
        if lcls not in ("water_river", "water_lake"):
            continue
        simp_w = []
        for poly in polys:
            ring = poly[0]
            area = abs(ring_signed_area(ring))
            min_a = 1.8e-5 if lcls == "water_river" else 3.0e-5
            if area < min_a:
                continue
            sr = rdp_simplify(ring, 0.00035)
            if len(sr) >= 4:
                simp_w.append([sr])
        if simp_w:
            blob = encode_wkb_polygons(simp_w)
            if blob:
                overview_polys.append((lcls, "overview", blob))
                ov_water_cnt += 1

    print(
        f"[OpenData-NLSC] Built in {time.time()-t0:.1f}s: admin_regions={len(admin_regions)}, "
        f"admin_polygons={len(admin_polygons)}, boundary_lines={len(boundary_rows)} "
        f"(county={len(county_lines)}, town={len(town_lines)}), "
        f"overview_polys={len(overview_polys)} (landmass={len(overview_polys)-ov_water_cnt}, water={ov_water_cnt})",
        flush=True,
    )
    return {
        "admin_regions": admin_regions,
        "admin_polygons": admin_polygons,
        "admin_boundary_lines": boundary_rows,
        "overview_polys": overview_polys,
        "town_lookup": town_lookup_polys,
    }


# =============================================================================
# 3. 100% OSM Auto-Generated Intersections Search Index
# =============================================================================
def build_osm_intersections(
    nodes_wgs: dict[int, tuple[float, float]],
    links: list[dict],
    town_lookup: list[tuple[str, str, tuple[float, float, float, float], list[list[tuple[float, float]]]]],
) -> list[tuple[int, str, str, str, str, str, bytes]]:
    """Generate clean, deduplicated intersection search records 100% from OSM road_nodes + road_links + NLSC admin polygons."""
    t0 = time.time()
    # Build 0.05-deg spatial index over 368 town polygons for fast O(1) point-in-polygon
    tgrid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    for idx, (_c, _t, (x0, x1, y0, y1), _rings) in enumerate(town_lookup):
        for gx in range(int(math.floor(x0 * 20.0)), int(math.floor(x1 * 20.0)) + 1):
            for gy in range(int(math.floor(y0 * 20.0)), int(math.floor(y1 * 20.0)) + 1):
                tgrid[(gx, gy)].append(idx)

    def lookup_town(lon: float, lat: float) -> tuple[str, str]:
        for idx in tgrid.get((int(math.floor(lon * 20.0)), int(math.floor(lat * 20.0))), ()):
            cname, tname, (x0, x1, y0, y1), rings = town_lookup[idx]
            if x0 <= lon <= x1 and y0 <= lat <= y1:
                for ring in rings:
                    if point_in_ring(lon, lat, ring):
                        return cname, tname
        return "", ""

    def clean_road_name(nm: str) -> str:
        s = (nm or "").strip()
        if not s:
            return ""
        # Skip freeway/expressway ramp names, unnamed numbers, or overly generic strings
        if any(k in s for k in ("匝道", "連絡道", "聯絡道", "系統交流道", "便道")):
            return ""
        return s

    # Collect named surface roads touching each OSM node
    node_roads: dict[int, set[str]] = collections.defaultdict(set)
    for l in links:
        if l is None:
            continue
        if l["road_class"] in ("freeway", "expressway") or l["is_ramp"] or l["road_form"] == "service_area":
            continue
        nm = clean_road_name(l["name"])
        if not nm:
            continue
        node_roads[l["from_node"]].add(nm)
        node_roads[l["to_node"]].add(nm)

    # Deduplicate (county, town, road_a, road_b) within ~180m (collapses divided-boulevard multi-node boxes into 1 clean result!)
    seen_pairs: dict[tuple[str, str, str, str], list[tuple[float, float]]] = collections.defaultdict(list)
    out: list[tuple[int, str, str, str, str, str, bytes]] = []
    iid = 0

    for nid, rset in node_roads.items():
        if len(rset) < 2 or len(rset) > 8:
            continue
        pt = nodes_wgs.get(nid)
        if not pt:
            continue
        lon, lat = pt
        county, town = lookup_town(lon, lat)
        if not county:
            continue
        rlist = sorted(rset)
        for i in range(len(rlist)):
            ra = rlist[i]
            for j in range(i + 1, len(rlist)):
                rb = rlist[j]
                # Skip trivial parent-alley self-intersections like "華新街" x "華新街109巷" ONLY? No, users DO search "忠孝東路 x 216巷"!
                # Only skip exact same base when one is just "一段"/"二段" continuation of the same road!
                ba = re.sub(r"[一二三四五六七八九十]+段$", "", ra)
                bb = re.sub(r"[一二三四五六七八九十]+段$", "", rb)
                if ba and ba == bb:
                    continue
                key = (county, town, ra, rb)
                prev_pts = seen_pairs[key]
                too_close = False
                for px, py in prev_pts:
                    if (lon - px) ** 2 + (lat - py) ** 2 < 0.0018 ** 2:  # ~180m
                        too_close = True
                        break
                if too_close:
                    continue
                prev_pts.append((lon, lat))
                iid += 1
                desc = f"{county}{town} {ra} × {rb}"
                out.append((iid, county, town, ra, rb, desc, wkb_point(lon, lat)))

    print(f"[OpenData-Intersections] Generated {len(out):,} 100% OSM intersections in {time.time()-t0:.1f}s", flush=True)
    return out


# =============================================================================
# 4. 100% Open Mileage Markers (OSM THB dataset=7040 + Freeway Bureau TISV VD/ETag)
# =============================================================================
def _parse_km_float(txt: str) -> float | None:
    if not txt:
        return None
    s = txt.strip().upper().replace(" ", "")
    m = re.match(r"^(\d+(?:\.\d+)?)K\+(\d+(?:\.\d+)?)$", s)
    if m:
        return float(m.group(1)) + float(m.group(2)) / 1000.0
    m = re.match(r"^(\d+(?:\.\d+)?)K$", s)
    if m:
        return float(m.group(1))
    m = re.match(r"^(\d+(?:\.\d+)?)$", s)
    if m:
        return float(m.group(1))
    return None


def _dir_to_bearing_hint(d: str) -> float | None:
    return {"N": 0.0, "NE": 45.0, "E": 90.0, "SE": 135.0, "S": 180.0, "SW": 225.0, "W": 270.0, "NW": 315.0}.get((d or "").upper())


def load_tisv_freeway_mileposts(vd_xml: str, etag_xml: str) -> list[dict]:
    """Parse official Freeway Bureau TISV VD.xml & ETag.xml into exact freeway milepost points."""
    pts: list[dict] = []

    def parse_file(path: str, item_tag: str, is_etag: bool):
        if not path or not os.path.exists(path):
            return
        tree = ET.parse(path)
        root = tree.getroot()
        ns_uri = root.tag.split("}")[0].strip("{") if "}" in root.tag else ""
        p = f"{{{ns_uri}}}" if ns_uri else ""
        for el in root.iter(f"{p}{item_tag}"):
            rname = (el.findtext(f"{p}RoadName") or "").strip()
            if not rname.startswith("國道"):
                continue
            lon_s = el.findtext(f"{p}PositionLon")
            lat_s = el.findtext(f"{p}PositionLat")
            mile_s = el.findtext(f"{p}LocationMile")
            if not (lon_s and lat_s and mile_s):
                continue
            try:
                lon, lat = float(lon_s), float(lat_s)
            except ValueError:
                continue
            km = _parse_km_float(mile_s)
            if km is None or km < 0 or km > 500:
                continue
            rdir = (el.findtext(f"{p}RoadDirection") or "").strip().upper()
            bearing = ""
            if not is_etag:
                dl = el.find(f".//{p}DetectionLink")
                if dl is not None:
                    rdir = rdir or (dl.findtext(f"{p}RoadDirection") or "").strip().upper()
                    bearing = (dl.findtext(f"{p}Bearing") or "").strip().upper()
                vdid = el.findtext(f"{p}VDID") or ""
                # Only mainline VDs (skip ramps '-I-' / '-O-' / '-R-')
                if any(tok in vdid for tok in ("-I-", "-O-", "-R-", "-L-")):
                    continue
            is_elev = ("高架" in rname or "汐止五股" in rname or "五股楊梅" in rname)
            m_rd = re.match(r"^(國道\d+號?甲?)", rname)
            canon_road = m_rd.group(1) if m_rd else rname
            pts.append({
                "road": canon_road,
                "dir": rdir,
                "bearing": bearing,
                "elevated": is_elev,
                "km": km,
                "lon": lon,
                "lat": lat,
            })

    parse_file(vd_xml, "VD", False)
    parse_file(etag_xml, "ETag", True)
    return pts


def build_open_mileage_markers(
    pbf_path: str,
    vd_xml: str,
    etag_xml: str,
    links: list[dict],
    sidx,
    wgs84_to_twd97,
) -> list[tuple[int, float, int]]:
    """
    Build 100% open road_mileage_markers from:
      - OSM official THB dataset=7040 provincial highway milestones (9,102 nodes -> integer km markers)
      - OSM expressway motorway_junction exit numbers (757 anchors on 台61..台88 -> 1-km interpolated along expressways!)
      - Freeway Bureau TISV VD.xml (3,306) + ETag.xml (343) freeway mileposts (1-km precision on all freeways)
    """
    t0 = time.time()
    seen: set[tuple[int, int]] = set()
    out: list[tuple[int, float, int]] = []
    prov_cnt = 0
    exp_cnt = 0
    fwy_cnt = 0

    def emit_with_parallel_carriageway(x97: float, y97: float, km_int: int, allowed_cls: set[str], prefer_nm: str, rref_hint: str = "", prefer_elev: bool | None = None, hdg: float | None = None) -> int:
        added = 0
        m = sidx.match_link(
            x97, y97, hdg, max_dist_m=55.0, max_angle_deg=(70.0 if hdg is not None else 180.0),
            allowed_classes=allowed_cls, prefer_name=prefer_nm, prefer_elevated=prefer_elev,
        )
        if not m:
            m = sidx.match_link(x97, y97, None, max_dist_m=65.0, max_angle_deg=180.0, allowed_classes=allowed_cls, prefer_name=prefer_nm)
        if not m:
            return 0
        lid, dstr, off_m, _ = m
        if (lid, km_int) not in seen:
            seen.add((lid, km_int))
            out.append((lid, float(off_m), km_int))
            added += 1
        # Also mirror onto opposite carriageway of divided expressways/highways (within 38m, same route_ref)
        ol = links[lid]
        rref = ol.get("route_ref") or rref_hint
        if hdg is None and ol["oneway"] != "both" and rref:
            pts = ol["pts97"]
            fwd_b = (math.degrees(math.atan2(pts[-1][0] - pts[0][0], pts[-1][1] - pts[0][1])) + 360.0) % 360.0
            opp_b = (fwd_b + 180.0) % 360.0 if dstr == "forward" else fwd_b
            m2 = sidx.match_link(x97, y97, opp_b, max_dist_m=42.0, max_angle_deg=45.0, allowed_classes=allowed_cls, prefer_name=prefer_nm, prefer_elevated=prefer_elev)
            if m2 and m2[0] != lid and (links[m2[0]].get("route_ref") == rref or links[m2[0]]["road_class"] == ol["road_class"]):
                if (m2[0], km_int) not in seen:
                    seen.add((m2[0], km_int))
                    out.append((m2[0], float(m2[2]), km_int))
                    added += 1
        return added

    # 1. Provincial milestones (THB dataset=7040) + Expressway exit km anchors (motorway_junction ref on 台61..台88)
    hwy_classes = {"expressway", "highway", "arterial", "major_road"}
    exp_anchors: dict[str, list[tuple[int, float, float]]] = collections.defaultdict(list)  # route_ref -> [(km, x97, y97)]
    for n in (
        osmium.FileProcessor(pbf_path)
        .with_filter(osmium.filter.EntityFilter(osmium.osm.NODE))
        .with_filter(osmium.filter.KeyFilter("highway"))
    ):
        hw = n.tags.get("highway")
        if hw == "milestone":
            if n.tags.get("tourism") == "information":
                continue
            net = (n.tags.get("network") or n.tags.get("ref") or "").strip()
            if "步道" in net:
                continue
            if not ("台" in net or n.tags.get("highway:TW:dataset") == "7040"):
                continue
            km_f = _parse_km_float(n.tags.get("distance", ""))
            if km_f is None or km_f < 0 or km_f > 600:
                continue
            km_int = int(round(km_f))
            if abs(km_f - km_int) > 0.08:
                continue
            x97, y97 = wgs84_to_twd97(n.location.lon, n.location.lat)
            prov_cnt += emit_with_parallel_carriageway(x97, y97, km_int, hwy_classes, net, rref_hint=net)
        elif hw == "motorway_junction":
            ref_raw = (n.tags.get("ref") or "").strip()
            m_km = re.match(r"^(\d+)[A-Za-z]?$", ref_raw)
            if not m_km:
                continue
            km_int = int(m_km.group(1))
            if km_int > 450:
                continue
            x97, y97 = wgs84_to_twd97(n.location.lon, n.location.lat)
            m = sidx.match_link(x97, y97, None, max_dist_m=55.0, max_angle_deg=180.0, allowed_classes={"expressway"})
            if m:
                ol = links[m[0]]
                rref = ol.get("route_ref") or ""
                if rref.startswith("台"):
                    exp_anchors[rref].append((km_int, x97, y97))
                    exp_cnt += emit_with_parallel_carriageway(x97, y97, km_int, {"expressway"}, ol["name"], rref_hint=rref, prefer_elev=bool(ol["is_elevated"]))

    # Interpolate intermediate 1-km markers along expressways between consecutive interchange anchors
    for rref, pts_list in exp_anchors.items():
        # Average anchor coords per integer km
        by_km: dict[int, list[tuple[float, float]]] = collections.defaultdict(list)
        for k, x, y in pts_list:
            by_km[k].append((x, y))
        sorted_kms = sorted((k, sum(p[0] for p in v) / len(v), sum(p[1] for p in v) / len(v)) for k, v in by_km.items())
        for i in range(len(sorted_kms) - 1):
            k0, x0, y0 = sorted_kms[i]
            k1, x1, y1 = sorted_kms[i + 1]
            dk = k1 - k0
            if dk <= 1 or dk > 25:
                continue
            dist_m = math.hypot(x1 - x0, y1 - y0)
            if dist_m < dk * 500.0 or dist_m > dk * 1600.0:
                continue
            for km_mid in range(k0 + 1, k1):
                t = (km_mid - k0) / dk
                xm = x0 + t * (x1 - x0)
                ym = y0 + t * (y1 - y0)
                exp_cnt += emit_with_parallel_carriageway(xm, ym, km_mid, {"expressway"}, rref, rref_hint=rref)

    # 2. Freeway milestones from official Freeway Bureau TISV VD.xml + ETag.xml
    fwy_pts = load_tisv_freeway_mileposts(vd_xml, etag_xml)
    best_by_km: dict[tuple[str, str, bool, int], tuple[float, dict]] = {}
    for pt in fwy_pts:
        kmi = int(round(pt["km"]))
        err = abs(pt["km"] - kmi)
        key = (pt["road"], pt["dir"], pt["elevated"], kmi)
        cur = best_by_km.get(key)
        if cur is None or err < cur[0]:
            best_by_km[key] = (err, pt)

    for (_rd, _dr, elev, kmi), (err, pt) in best_by_km.items():
        if err > 0.48:
            continue
        x97, y97 = wgs84_to_twd97(pt["lon"], pt["lat"])
        hdg = _dir_to_bearing_hint(pt["bearing"]) or _dir_to_bearing_hint(pt["dir"])
        fwy_cnt += emit_with_parallel_carriageway(x97, y97, kmi, {"freeway"}, pt["road"], rref_hint=pt["road"], prefer_elev=elev, hdg=hdg)

    out.sort(key=lambda r: (r[0], r[1]))
    print(
        f"[OpenData-Mileages] Built {len(out):,} official mileage markers "
        f"(prov_OSM_7040={prov_cnt:,}, exp_OSM_interchange={exp_cnt:,}, freeway_TISV={fwy_cnt:,}) in {time.time()-t0:.1f}s",
        flush=True,
    )
    return out


# =============================================================================
# 5. 100% Open Highway Facilities (OSM motorway_junction + services/rest_area)
# =============================================================================
def _bearing_to_tw_dir(brg: float, route_ref: str) -> str:
    # East-west freeways/expressways (even numbers: 國2, 國4, 國6, 國8, 國10, 台62..台88) vs N-S odd numbers
    ew_routes = ("國道2", "國道4", "國道6", "國道8", "國道10", "台62", "台64", "台66", "台68", "台72", "台76", "台78", "台82", "台84", "台86", "台88")
    is_ew = any(route_ref.startswith(p) for p in ew_routes)
    if is_ew:
        return "東行" if (0.0 <= brg < 180.0) else "西行"
    return "北上" if (brg < 90.0 or brg >= 270.0) else "南下"


def _short_route_prefix(route_ref: str) -> str:
    m = re.match(r"^國道(\d+甲?)", route_ref or "")
    if m:
        return f"國{m.group(1)}"
    m = re.match(r"^(台\d+甲?)", route_ref or "")
    if m:
        return m.group(1)
    return ""


def build_open_highway_facilities(
    pbf_path: str,
    links: list[dict],
    sidx,
    wgs84_to_twd97,
    bearing_deg,
) -> list[tuple[int, int, str, str, str, bytes]]:
    """Build 100% OSM highway_facilities (interchanges + freeway service/rest areas)."""
    t0 = time.time()
    out: list[tuple[int, int, str, str, str, bytes]] = []
    seen_name_link: set[tuple[int, str]] = set()
    fid = 0

    # 1. All OSM motorway_junction nodes (989 interchanges across all freeways & expressways!)
    for n in (
        osmium.FileProcessor(pbf_path)
        .with_filter(osmium.filter.EntityFilter(osmium.osm.NODE))
        .with_filter(osmium.filter.KeyFilter("highway"))
    ):
        if n.tags.get("highway") != "motorway_junction":
            continue
        nm = norm_tw_name(n.tags.get("name:zh") or n.tags.get("name") or "")
        if not nm:
            continue
        lon, lat = n.location.lon, n.location.lat
        x97, y97 = wgs84_to_twd97(lon, lat)
        m = sidx.match_link(x97, y97, None, max_dist_m=55.0, max_angle_deg=180.0, allowed_classes={"freeway", "expressway"})
        if not m:
            continue
        lid, dstr, _, _ = m
        ol = links[lid]
        pts = ol["pts97"]
        brg = bearing_deg(pts[0][0], pts[0][1], pts[-1][0], pts[-1][1]) if dstr == "forward" else bearing_deg(pts[-1][0], pts[-1][1], pts[0][0], pts[0][1])
        rref = ol.get("route_ref") or ol["name"] or ""
        pfx = _short_route_prefix(rref)
        tw_dir = _bearing_to_tw_dir(brg, rref)
        full_nm = f"{pfx}-{nm}-{tw_dir}出口" if pfx else f"{nm}-{tw_dir}出口"
        if (lid, full_nm) in seen_name_link:
            continue
        seen_name_link.add((lid, full_nm))
        fid += 1
        code = f"OSM{fid:04d}"
        out.append((fid, lid, dstr, full_nm, code, wkb_point(lon, lat)))

    # 2. All OSM freeway service areas & rest areas (ways/areas tagged highway=services / rest_area)
    svc_seen: set[str] = set()
    for w in (
        osmium.FileProcessor(pbf_path)
        .with_locations("flex_mem")
        .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
        .with_filter(osmium.filter.KeyFilter("highway"))
    ):
        hw = w.tags.get("highway")
        if hw not in ("services", "rest_area"):
            continue
        nm = norm_tw_name(w.tags.get("name:zh") or w.tags.get("name") or "")
        if not nm or not any(k in nm for k in ("服務區", "休息站")):
            continue
        coords = [(nd.lon, nd.lat) for nd in w.nodes if nd.location.valid()]
        if not coords:
            continue
        lon = sum(c[0] for c in coords) / len(coords)
        lat = sum(c[1] for c in coords) / len(coords)
        x97, y97 = wgs84_to_twd97(lon, lat)
        # Match nearest freeway mainline (service areas sit ~120-260m beside freeway mainline!)
        m = sidx.match_link(x97, y97, None, max_dist_m=320.0, max_angle_deg=180.0, allowed_classes={"freeway"})
        if not m:
            continue
        lid, dstr, _, _ = m
        ol = links[lid]
        rref = ol.get("route_ref") or ol["name"] or ""
        pfx = _short_route_prefix(rref)
        pts = ol["pts97"]
        brg = bearing_deg(pts[0][0], pts[0][1], pts[-1][0], pts[-1][1]) if dstr == "forward" else bearing_deg(pts[-1][0], pts[-1][1], pts[0][0], pts[0][1])
        tw_dir = _bearing_to_tw_dir(brg, rref)
        full_nm = f"{pfx}-{nm}-{tw_dir}" if pfx else f"{nm}-{tw_dir}"
        if full_nm in svc_seen:
            continue
        svc_seen.add(full_nm)
        fid += 1
        out.append((fid, lid, dstr, full_nm, f"SVC{fid:04d}", wkb_point(lon, lat)))

    print(f"[OpenData-Facilities] Built {len(out):,} 100% OSM highway facilities (interchanges + {len(svc_seen)} service areas) in {time.time()-t0:.1f}s", flush=True)
    return out


# =============================================================================
# 6. 100% Official Freeway Bureau Open Shoulders (1151005 Schedule + TISV VD/ETag)
# =============================================================================
def build_open_shoulders_official(
    shoulders_json_path: str,
    vd_xml: str,
    etag_xml: str,
    links: list[dict],
    adj: dict,
    sidx,
    wgs84_to_twd97,
) -> list[tuple[int, int, float, str, str]]:
    """Map official 2026-10-05 Freeway Bureau open-shoulder zones onto OSM freeway link paths."""
    t0 = time.time()
    zones = json.load(open(shoulders_json_path, "r", encoding="utf-8"))
    fwy_pts = load_tisv_freeway_mileposts(vd_xml, etag_xml)

    # Index TISV mileposts by (road, dir, elevated) sorted by km
    by_corridor: dict[tuple[str, str, bool], list[dict]] = collections.defaultdict(list)
    for pt in fwy_pts:
        by_corridor[(pt["road"], pt["dir"], pt["elevated"])].append(pt)
    for k in by_corridor:
        by_corridor[k].sort(key=lambda p: p["km"])

    def locate_km(road: str, rdir: str, elev: bool, target_km: float) -> tuple[float, float, float | None] | None:
        arr = by_corridor.get((road, rdir, elev)) or by_corridor.get((road, rdir, False))
        if not arr:
            return None
        # Find bracketing points for linear interpolation (or nearest within 3km)
        best = min(arr, key=lambda p: abs(p["km"] - target_km))
        if abs(best["km"] - target_km) > 3.5:
            return None
        # Try interpolation between neighbors
        for i in range(len(arr) - 1):
            a, b = arr[i], arr[i + 1]
            if a["km"] <= target_km <= b["km"] and (b["km"] - a["km"]) <= 4.0:
                t = (target_km - a["km"]) / max(1e-6, b["km"] - a["km"])
                lon = a["lon"] + t * (b["lon"] - a["lon"])
                lat = a["lat"] + t * (b["lat"] - a["lat"])
                hdg = _dir_to_bearing_hint(a["bearing"]) or _dir_to_bearing_hint(rdir)
                return lon, lat, hdg
        return best["lon"], best["lat"], (_dir_to_bearing_hint(best["bearing"]) or _dir_to_bearing_hint(rdir))

    def bfs_freeway_path(s_lid: int, s_fwd: bool, e_lid: int, e_fwd: bool, max_hops: int = 28) -> list[tuple[int, bool]] | None:
        if s_lid == e_lid and s_fwd == e_fwd:
            return [(s_lid, s_fwd)]
        q = collections.deque([([(s_lid, s_fwd)], links[s_lid]["to_node"] if s_fwd else links[s_lid]["from_node"])])
        vis = {(s_lid, s_fwd)}
        while q:
            path, nd = q.popleft()
            if len(path) >= max_hops:
                continue
            for olid, ofwd, nxt, _ in adj.get(nd, ()):
                ol = links[olid]
                if ol["road_class"] != "freeway":
                    continue
                if olid == e_lid and ofwd == e_fwd:
                    return path + [(olid, ofwd)]
                if (olid, ofwd) in vis:
                    continue
                vis.add((olid, ofwd))
                q.append((path + [(olid, ofwd)], nxt))
        return None

    out: list[tuple[int, int, float, str, str]] = []
    zid = 0
    for z in zones:
        p0 = locate_km(z["road"], z["dir"], z["elevated"], z["start_km"])
        p1 = locate_km(z["road"], z["dir"], z["elevated"], z["end_km"])
        if not p0 or not p1:
            continue
        x0, y0 = wgs84_to_twd97(p0[0], p0[1])
        x1, y1 = wgs84_to_twd97(p1[0], p1[1])
        # Use exact chord bearing from start_km -> end_km (accurate even when N-S freeway curves E-W!)
        chord_brg = (math.degrees(math.atan2(x1 - x0, y1 - y0)) + 360.0) % 360.0
        m0 = sidx.match_link(x0, y0, chord_brg, max_dist_m=90.0, max_angle_deg=75.0, allowed_classes={"freeway"}, prefer_elevated=z["elevated"])
        if not m0:
            m0 = sidx.match_link(x0, y0, p0[2], max_dist_m=120.0, max_angle_deg=85.0, allowed_classes={"freeway"}, prefer_elevated=z["elevated"])
        m1 = sidx.match_link(x1, y1, chord_brg, max_dist_m=90.0, max_angle_deg=75.0, allowed_classes={"freeway"}, prefer_elevated=z["elevated"])
        if not m1:
            m1 = sidx.match_link(x1, y1, p1[2], max_dist_m=120.0, max_angle_deg=85.0, allowed_classes={"freeway"}, prefer_elevated=z["elevated"])
        if not m0 or not m1:
            continue
        seq = bfs_freeway_path(m0[0], m0[1] == "forward", m1[0], m1[1] == "forward")
        if not seq:
            # Fallback: just use start & end link if ramp exit broke mainline continuity
            seq = [(m0[0], m0[1] == "forward")]
            if m1[0] != m0[0]:
                seq.append((m1[0], m1[1] == "forward"))
        lpath = ",".join(f"{'+' if f else '-'}{lid}" for lid, f in seq)
        length_m = float(abs(z["end_km"] - z["start_km"]) * 1000.0)
        # Format JSON with standard ": " spacing required by builder_snet.cpp!
        sched_json = json.dumps(z["schedules"], ensure_ascii=False)
        zid += 1
        out.append((zid, int(z["speed_limit_kmh"]), length_m, lpath, sched_json))

    print(f"[OpenData-Shoulders] Mapped {len(out)}/{len(zones)} official 2026-10-05 Freeway Bureau open-shoulder zones in {time.time()-t0:.1f}s", flush=True)
    return out


# =============================================================================
# 7. 100% Official TaiRON / TaiBIF Roadkill Wildlife Warning Zones (CC-BY 4.0)
# =============================================================================
def build_open_wildlife_zones(
    taibif_dwca_zip: str,
    links: list[dict],
    sidx,
    wgs84_to_twd97,
    target_zones: int = 230,
) -> list[tuple[int, int, str, float, bytes]]:
    """
    Cluster 46,416 verified Taiwan Roadkill Observation Network (TaiRON, CC-BY 4.0) records onto OSM roads
    to extract Taiwan's top ~230 high-risk wildlife roadkill warning zones!
    """
    t0 = time.time()
    # Weight protected / notable roadkill taxa (mammals, land crabs, amphibians, reptiles) higher
    TAXA_WEIGHT = {
        "Mammalia": 3.0,      # 石虎、穿山甲、白鼻心、鼬獾、山羌
        "Malacostraca": 2.5,  # 陸蟹（墾丁/綠島/台26/台11熱點）
        "Amphibia": 1.8,      # 青蛙/蟾蜍（繁殖遷徙熱點）
        "Reptilia": 1.5,      # 蛇類/龜類
        "Aves": 1.0,
    }
    HIGH_PRIORITY_SPECIES = (
        "Prionailurus bengalensis",  # 石虎
        "Manis pentadactyla",        # 穿山甲
        "Paguma larvata",            # 白鼻心
        "Melogale moschata",         # 鼬獾
        "Muntiacus reevesi",         # 山羌
        "Herpestes urva",            # 食蟹獴
        "Cardisoma", "Gecarcoidea", "Discoplax", "Sesarmops",  # 陸蟹
    )

    # Aggregate into 250m TWD97 grid cells
    cells: dict[tuple[int, int], list] = {}  # (gx, gy) -> [score, count, sum_lon, sum_lat]
    total_obs = 0
    with zipfile.ZipFile(taibif_dwca_zip) as zf:
        occ_name = next(n for n in zf.namelist() if "occurrence" in n.lower())
        with zf.open(occ_name) as f:
            rdr = csv.DictReader(io.TextIOWrapper(f, encoding="utf-8", errors="replace"), delimiter="\t")
            for row in rdr:
                try:
                    lat = float(row.get("decimalLatitude") or "")
                    lon = float(row.get("decimalLongitude") or "")
                except ValueError:
                    continue
                if not (119.3 <= lon <= 122.1 and 21.85 <= lat <= 25.35):
                    continue
                total_obs += 1
                cls_nm = row.get("class") or ""
                sci = row.get("scientificName") or ""
                w = TAXA_WEIGHT.get(cls_nm, 1.0)
                if any(sp in sci for sp in HIGH_PRIORITY_SPECIES):
                    w *= 2.5
                x97, y97 = wgs84_to_twd97(lon, lat)
                key = (int(math.floor(x97 / 250.0)), int(math.floor(y97 / 250.0)))
                c = cells.get(key)
                if c is None:
                    cells[key] = [w, 1, lon, lat]
                else:
                    c[0] += w
                    c[1] += 1
                    c[2] += lon
                    c[3] += lat

    # Rank candidate hotspots (require >= 6 observations in a 250m cell to guarantee genuine roadkill hotspot!)
    ranked = [
        (c[0], c[1], c[2] / c[1], c[3] / c[1])
        for c in cells.values()
        if c[1] >= 6
    ]
    ranked.sort(key=lambda x: x[0], reverse=True)

    surface_classes = {"highway", "arterial", "major_road", "minor_road", "collector", "local"}
    chosen_xy: list[tuple[float, float]] = []
    out: list[tuple[int, int, str, float, bytes]] = []
    zid = 0
    for _score, _cnt, lon, lat in ranked:
        if len(out) >= target_zones:
            break
        x97, y97 = wgs84_to_twd97(lon, lat)
        # Keep >= 450m spacing between distinct warning zones so alerts never spam consecutively
        if any((x97 - cx) ** 2 + (y97 - cy) ** 2 < 450.0 ** 2 for cx, cy in chosen_xy):
            continue
        m = sidx.match_link(x97, y97, None, max_dist_m=55.0, max_angle_deg=180.0, allowed_classes=surface_classes)
        if not m:
            continue
        lid, dstr, off_m, _ = m
        chosen_xy.append((x97, y97))
        zid += 1
        out.append((zid, lid, dstr, float(off_m), wkb_point(lon, lat)))

    print(
        f"[OpenData-Wildlife] Clustered {total_obs:,} TaiRON CC-BY 4.0 records -> "
        f"{len(out)} verified wildlife roadkill zones in {time.time()-t0:.1f}s",
        flush=True,
    )
    return out
