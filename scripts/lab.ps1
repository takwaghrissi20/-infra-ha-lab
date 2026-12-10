# Runs a Makefile target inside the toolbox container: .\scripts\lab.ps1 up
Set-Location (Join-Path $PSScriptRoot "..")
docker network inspect kind *> $null
if ($LASTEXITCODE -ne 0) { docker network create kind | Out-Null }
docker compose run --rm toolbox make @args
exit $LASTEXITCODE
