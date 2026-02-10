# Local development runner for Task Scheduler
# Prerequisites: Docker Desktop running (for Postgres + Redis), Python 3.11+

# Don't stop on stderr from external commands
$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ProjectRoot

Write-Host "=== Task Scheduler - Local Run ===" -ForegroundColor Cyan

# 1. Ensure .env exists
if (!(Test-Path .env)) {
    Copy-Item .env.example .env
    Write-Host "Created .env from .env.example" -ForegroundColor Yellow
}

# 2. Start Postgres and Redis via Docker
Write-Host "`nStarting PostgreSQL and Redis..." -ForegroundColor Cyan
try {
    docker-compose -f docker-compose.local.yml up -d 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Docker failed" }
} catch {
    Write-Host "ERROR: Docker failed. Is Docker Desktop running?" -ForegroundColor Red
    Write-Host "Please start Docker Desktop and run this script again." -ForegroundColor Yellow
    exit 1
}

# Wait for services
Write-Host "Waiting for PostgreSQL..." -ForegroundColor Gray
Start-Sleep -Seconds 5

# 3. Set env vars
$env:DATABASE_URL = "postgresql://postgres:postgres@localhost:5432/task_scheduler"
$env:REDIS_URL = "redis://localhost:6379/0"
$env:CELERY_BROKER_URL = "redis://localhost:6379/1"

# 4. Run migrations
Write-Host "`nRunning database migrations..." -ForegroundColor Cyan
$migrateOk = $false
foreach ($attempt in 1..3) {
    python -m alembic upgrade head 2>$null
    if ($LASTEXITCODE -eq 0) { $migrateOk = $true; break }
    Write-Host "Migration attempt $attempt failed. Retrying in 5s..." -ForegroundColor Yellow
    Start-Sleep -Seconds 5
}
if (-not $migrateOk) {
    Write-Host "Migration failed after 3 attempts. Check PostgreSQL is running." -ForegroundColor Red
    exit 1
}

# 5. Start API in background
Write-Host "`nStarting API server at http://localhost:8000" -ForegroundColor Green
$apiProcess = Start-Process -FilePath "python" -ArgumentList "-m","uvicorn","app.main:app","--host","0.0.0.0","--port","8000" -WorkingDirectory $ProjectRoot -PassThru -WindowStyle Hidden
$env:DATABASE_URL = "postgresql://postgres:postgres@localhost:5432/task_scheduler"
$env:REDIS_URL = "redis://localhost:6379/0"
$env:CELERY_BROKER_URL = "redis://localhost:6379/1"

# 6. Start Celery worker in background
Write-Host "Starting Celery worker (US region)..." -ForegroundColor Green
$env:REGION = "US"
$workerProcess = Start-Process -FilePath "python" -ArgumentList "-m","celery","-A","app.workers.celery_app","worker","-Q","us-tasks,celery","-l","info","--concurrency=2" -WorkingDirectory $ProjectRoot -PassThru -WindowStyle Hidden

# Wait for API to be ready
Write-Host "`nWaiting for API to start..." -ForegroundColor Gray
$maxWait = 30
$ready = $false
for ($i = 0; $i -lt $maxWait; $i++) {
    try {
        $r = Invoke-WebRequest -Uri "http://localhost:8000/health/live" -UseBasicParsing -TimeoutSec 2 -ErrorAction SilentlyContinue
        if ($r.StatusCode -eq 200) { $ready = $true; break }
    } catch {}
    Start-Sleep -Seconds 1
}
if (-not $ready) {
    Write-Host "API did not start in time." -ForegroundColor Yellow
}
Write-Host "`n=== Ready ===" -ForegroundColor Green
Write-Host "  API:       http://localhost:8000" -ForegroundColor White
Write-Host "  Docs:      http://localhost:8000/docs" -ForegroundColor White
Write-Host "  Health:    http://localhost:8000/health/ready" -ForegroundColor White
Write-Host "`nPress Enter to stop all services..." -ForegroundColor Yellow
Read-Host

# Cleanup
try {
    if ($apiProcess -and !$apiProcess.HasExited) { Stop-Process -Id $apiProcess.Id -Force }
    if ($workerProcess -and !$workerProcess.HasExited) { Stop-Process -Id $workerProcess.Id -Force }
} catch {}
Write-Host "Stopped." -ForegroundColor Gray
