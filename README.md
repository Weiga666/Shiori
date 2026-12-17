# Shiori — Independent Offline iOS Navigation for Taiwan

**Shiori** is a standalone, personal-use iOS offline navigation application built with **Swift 6**, **C++20 (`ShioriMapCore v2`)**, **MapLibre Native Metal**, and an **open-standard PC-maintainable Taiwan map architecture**.

## Key Features

- **100% Offline 3-Vehicle Taiwan Navigation**
  - Dedicated road-right routing & restrictions for **Car (汽車)**, **Big Bike (大型重機 ≥250cc)**, and **Scooter (白牌機車)** including fast/slow lane separation, two-stage left turns (兩段式待轉), elevated/surface separation, and time-restricted turns.
  - **ALT 8-Landmark Bidirectional A\*** over zero-copy `mmap` `routing.snet` (`SNET0002`).
- **Dual Vector Source Metal Rendering (`shiori-base` + `shiori-live`)**
  - Pre-compiled **PMTiles v3** (`basemap.pmtiles`, `z5–z15`, GPU overzoomed smoothly to `z18`) with `< 0.5 ms` tile latency, 3D extruded buildings, hierarchical Taiwan road colors, and traffic signals.
  - Lightweight dynamic `shiori-live` overlay for 15-minute offline traffic ribbons, section speed corridors, and hot-updatable enforcement cameras.
- **Open-Standard Self-Maintained Map Pipeline**
  - Edit Taiwan roads, cameras, POIs, and 3D buildings directly in **QGIS** via `ShioriMaster.gpkg` (OGC GeoPackage 1.3).
  - Compile versioned mobile release bundles (`.smap`) using `Tools/ShioriMapBuilder` (C++20 multi-threaded compiler).
  - Hot-swap `< 2 MB` `alerts.sqlite` speed-camera patches or custom-drawn `junctions.spack` WebP/PNG packs independently across map versions via iOS **Files App / Open-In**, with lock-free RCU zero-downtime switching and 1-tap version rollback.
- **Top-Down Tactical Junction Fallback View**
  - Displays your custom-drawn WebP/PNG junction views from `junctions.spack` at full card width.
  - For intersections not yet drawn, automatically switches to a **120Hz heading-up real-geometry Top-Down Tactical Overview** (with glowing active route chevron, competing branches, highway signboard pill, and lane guidance), or a compact Signboard & Lane Card.
- **Liquid Glass HUD, Dynamic Island & Custom Voice Studio**
  - Adaptive portrait & landscape Liquid Glass driving HUD, Dynamic Island & Lock Screen Live Activities, Trip BlackBox recorder, 137-slot Custom Voice Pack Studio (`.svoice`), and optional native VOICEVOX (`.vvm`) synthesis for Japanese guidance.

## Repository Structure

```
Shiori/
├── App/
│   ├── Sources/                  # Swift 6 iOS App (HUD, Map, Vault, VoicePackKit, BlackBox)
│   ├── Resources/                # Info.plist, Assets.xcassets, PrivacyInfo.xcprivacy
│   ├── LiveActivityExtension/    # Dynamic Island & Lock Screen Live Activity Widget
│   ├── ShareExtension/           # System Share Sheet -> shiori:// deep link
│   └── Tests/                    # NavVoiceGuidanceEngine unit tests
├── Packages/
│   └── ShioriMapCore/            # C++20 engine (SNET0002, PMTiles v3, SPACK001, SQLite FTS5/R-Tree)
│       ├── Sources/ShioriMapCore/
│       ├── Sources/ShioriMapCoreSwift/
│       ├── Sources/ShioriLiveActivityShared/
│       └── Tests/test_shiorimapcore.cpp
├── Tools/
│   ├── ShioriMapBuilder/         # C++20 compiler: ShioriMaster.gpkg -> .smap release modules
│   └── ShioriMapTools/           # pack_junctions.py, sync_open_data.py, diff_osm_roads.py
├── project.yml                   # XcodeGen project specification
└── .github/workflows/            # Unsigned SideStore / AltStore IPA build pipeline
```

## Importing Maps on iPhone

1. Build your `.smap` release pack (or standalone `alerts.sqlite` / `junctions.spack`) using `Tools/ShioriMapBuilder` and `Tools/ShioriMapTools/pack_junctions.py` — see [Tools/ShioriMapTools/README.md](Tools/ShioriMapTools/README.md).
2. Transfer the file via AirDrop, iCloud Drive, or Finder USB File Sharing (`Documents/ShioriMaps/`).
3. Tap the file in the iOS **Files** app and choose **Shiori**, or open **Settings → Offline Map & Backup → Map Versions**.
