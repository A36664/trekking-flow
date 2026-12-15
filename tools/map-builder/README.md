# Công cụ tạo bản đồ Offline Việt Nam (.pmtiles / .mbtiles)

Thư mục này dùng để cắt bản đồ nền **OpenStreetMap Việt Nam** theo từng cung rừng thành file nhẹ (vài chục MB) chép vào điện thoại chạy offline hoàn toàn với MapLibre / Flutter.

## 1. Tải dữ liệu bản đồ gốc (Miễn phí)
1. Tải file OpenStreetMap Việt Nam từ Geofabrik:
   - Link: `https://download.geofabrik.de/asia/vietnam-latest.osm.pbf`
   - Đặt vào: `tools/map-builder/data/vietnam-latest.osm.pbf`

## 2. Chạy script cắt bản đồ theo vùng núi
Chạy bằng PowerShell (cần Docker Desktop hoặc Java 21+ với `planetiler.jar`):

```powershell
# Ví dụ cắt vùng Tà Năng - Phan Dũng (~30-50 MB)
.\tools\map-builder\build-pmtiles.ps1 -RegionName "ta-nang" -Bounds "108.40,11.42,108.68,11.70"
```

## 3. Xuất file `.mbtiles` Raster/Topo để nạp trực tiếp vào App Flutter
App Flutter hỗ trợ đọc trực tiếp file **`.mbtiles` (SQLite raster PNG/JPG/WebP)** offline mà không cần mạng:
1. Bạn có thể tạo file `.mbtiles` vùng núi Việt Nam (chọn nguồn bản đồ **OpenTopoMap** hoặc **OpenStreetMap**, zoom 10–15) bằng công cụ miễn phí **MOBAC (Mobile Atlas Creator)** hoặc **QGIS** (*Generate XYZ tiles (MBTiles)*).
2. Chép file `.mbtiles` và `.gpx` vào điện thoại rồi vào app ở màn hình **T1 → Quản lý bản đồ & Chia sẻ Offline → Nạp file .mbtiles / .gpx**, hoặc phát qua **Wi-Fi cục bộ từ máy Leader** cho cả đoàn tải ngay tại chân núi.

## 4. Gợi ý tọa độ (Bounds) một số cung phổ biến
* **Tà Năng - Phan Dũng:** `108.40,11.42,108.68,11.70`
* **Bidoup - Núi Bà:** `108.45,12.02,108.78,12.25`
* **Lảo Thẩn / Bạch Mộc:** `103.55,22.45,103.85,22.72`
* **Fansipan:** `103.68,22.25,103.92,22.42`
