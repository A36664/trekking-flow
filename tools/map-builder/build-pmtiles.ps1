param(
  [string]$RegionName = "ta-nang",
  [string]$Bounds = "108.40,11.42,108.68,11.70",
  [string]$OsmFile = "$PSScriptRoot\data\vietnam-latest.osm.pbf",
  [string]$OutputDir = "$PSScriptRoot\output"
)

if (-not (Test-Path $OsmFile)) {
  Write-Host "Chua thay file OSM: $OsmFile" -ForegroundColor Yellow
  Write-Host "Hay tai tu: https://download.geofabrik.de/asia/vietnam-latest.osm.pbf"
  exit 1
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$outPath = Join-Path $OutputDir "$RegionName.pmtiles"

$docker = Get-Command docker -ErrorAction SilentlyContinue
if ($null -eq $docker) {
  Write-Host "Can cai Docker Desktop hoac tai planetiler.jar (Java 21+) de chay cat PMTiles." -ForegroundColor Red
  exit 1
}

Write-Host "Dang cat ban do offline [$RegionName] voi bounds [$Bounds]..." -ForegroundColor Cyan
docker run --rm -v "${PSScriptRoot}:/data" ghcr.io/onthegomap/planetiler:latest `
  --osm-path=/data/data/vietnam-latest.osm.pbf `
  --output="/data/output/$RegionName.pmtiles" `
  --bounds="$Bounds" `
  --maxzoom=14 `
  --force

Write-Host "Hoan tat: $outPath" -ForegroundColor Green
