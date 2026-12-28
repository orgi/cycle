# DWD radar fixtures

Answers of DWD's map server (`https://maps.dwd.de/geoserver/`), saved unmodified:

* `rv_20261214T2100_munich.tiff` — WCS 2.0.1 `GetCoverage` of `dwd__Niederschlagsradar`
  (the RV radar composite, mm per 5 minutes) for 14 Dec 2026 21:00 UTC, box 47.9-48.4° N,
  11.2-12.0° E, Deflate: light rain over Munich (3.7 KB).
* `rv_20261214T2100_graz.tiff` — the same for 47.0-47.1° N, 15.4-15.5° E: Graz, beyond
  DWD's radars (-999).
* `reference_time.json` — WMS 1.1.1 `GetFeatureInfo` of `dwd:Niederschlagsradar` at
  51.0° N 10.5° E on 15 Dec 2026: the newest analysis' time (`REFERENCE_TIME`).

Data: Deutscher Wetterdienst (DWD), licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

Used by `test/unit/dwd_radar_source_test.dart`.
