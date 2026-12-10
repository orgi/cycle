# OPERA radar fixture

`opera_dbzh_20261209T2035_head.tiff` is the first 30 726 bytes of
`OPERA@20261209T2035@0@DBZH.tiff` from EUMETNET's open radar data cache
(`https://s3.r1.cloud.eumetsat.int/openradar-24h/2026/12/09/OPERA/COMP/`):
the cloud-optimised GeoTIFF's header and the only tile of its coarsest
overview (16 km pixels, all of Europe). Truncated, otherwise unmodified.

OPERA composite © EUMETNET, licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

Used by `test/unit/cloud_geotiff_test.dart` and `test/unit/radar_frame_test.dart`.
