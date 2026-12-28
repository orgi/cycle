# OPERA radar fixtures

`opera_rate_20261214T0515_head.tiff` is the first 49 090 bytes of
`OPERA@20261214T0515@0@RATE.tiff` (the surface rain rate, mm/h, 2 km — what Radl draws
since 0.29.1) from the same cache
(`https://s3.r1.cloud.eumetsat.int/openradar-24h/2026/12/14/OPERA/COMP/`): its header and
the only tile of its coarsest overview (16 km pixels). Truncated, otherwise unmodified.

`opera_dbzh_20261209T2035_head.tiff` is the first 30 726 bytes of
`OPERA@20261209T2035@0@DBZH.tiff` from EUMETNET's open radar data cache
(`https://s3.r1.cloud.eumetsat.int/openradar-24h/2026/12/09/OPERA/COMP/`):
the cloud-optimised GeoTIFF's header and the only tile of its coarsest
overview (16 km pixels, all of Europe). Truncated, otherwise unmodified.

OPERA composite © EUMETNET, licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

The DBZH one is used by `test/unit/cloud_geotiff_test.dart`, `test/unit/radar_frame_test.dart`
and the raster tests; the RATE one by the controller and source tests.
