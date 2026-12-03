# Lab 5: start the whole stack, wait until it is live, run every Postman request.
# Usage (PowerShell, from the folder that holds this script):
#   powershell -ExecutionPolicy Bypass -File .\run-lab5.ps1
# Needs: Docker Desktop (running), Git for Windows, Node.js (for npx newman).
# Writes everything to .\results\ (summary.txt + one JSON report per run).

$ErrorActionPreference = "Continue"
$Here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo    = Join-Path $Here "kahoots-with-the-undead"
$Results = Join-Path $Here "results"
$Coll    = Join-Path $Here "lab5-sharding-replication.postman_collection.json"
New-Item -ItemType Directory -Force -Path $Results | Out-Null
$Log = Join-Path $Results "run.log"
Start-Transcript -Path $Log -Force | Out-Null

function Say($m) { Write-Host ("[{0}] {1}" -f (Get-Date -Format HH:mm:ss), $m) -ForegroundColor Cyan }
function Fail($m) { Write-Host "FAILED: $m" -ForegroundColor Red; Stop-Transcript | Out-Null; exit 1 }
function DC { & docker compose -f "$Repo\deploy\docker-compose.yml" --env-file "$Repo\deploy\.env" --profile monitoring @args }

# ---------------------------------------------------------------- 1. tools
Say "Checking the tools"
foreach ($t in "docker", "git") { if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Fail "$t is not installed" } }
& docker info --format "{{.ServerVersion}}" *> $null
if ($LASTEXITCODE -ne 0) { Fail "Docker Desktop is not running: start it and run this script again" }
if (-not (Get-Command npx -ErrorAction SilentlyContinue)) { Fail "Node.js is not installed (https://nodejs.org, LTS): Newman runs with npx" }
$Bash = @("C:\Program Files\Git\bin\bash.exe", "C:\Program Files (x86)\Git\bin\bash.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
foreach ($f in @($Coll)) { if (-not (Test-Path $f)) { Fail "missing $f (keep it next to this script)" } }

# ---------------------------------------------------------------- 2. code
if (-not (Test-Path "$Repo\.git")) {
  Say "Cloning the main repository"
  & git clone --branch development https://github.com/kahoots-undead-faf-team-6/kahoots-with-the-undead.git $Repo
  if ($LASTEXITCODE -ne 0) { Fail "git clone" }
} else {
  Say "Updating the main repository"
  & git -C $Repo fetch origin development; & git -C $Repo checkout development; & git -C $Repo pull --ff-only origin development
}

# ---------------------------------------------------------------- 3. secrets
if (-not (Test-Path "$Repo\deploy\.env")) {
  if (-not $Bash) { Fail "Git Bash not found: install Git for Windows (it runs deploy/setup-env.sh)" }
  Say "Writing deploy/.env (random secrets)"
  Push-Location $Repo; & $Bash deploy/setup-env.sh; Pop-Location
  if (-not (Test-Path "$Repo\deploy\.env")) { Fail "deploy/setup-env.sh did not write deploy/.env" }
}
$AdminKey = ((Get-Content "$Repo\deploy\.env" | Where-Object { $_ -match '^ADMIN_KEY=' }) -split '=', 2)[1]
if (-not $AdminKey) { Fail "ADMIN_KEY missing in deploy/.env" }

# ---------------------------------------------------------------- 4. images
Say "Pulling the images (first time: several minutes)"
DC pull --ignore-pull-failures
$Etl = "gabriel120405/etl-service:5.0.0"
& docker image inspect $Etl *> $null
if ($LASTEXITCODE -ne 0) {
  Say "$Etl is not on DockerHub yet: building it from the etl-service repo (development)"
  $EtlSrc = Join-Path $Here "etl-service"
  if (-not (Test-Path "$EtlSrc\.git")) { & git clone --branch development https://github.com/kahoots-undead-faf-team-6/etl-service.git $EtlSrc }
  else { & git -C $EtlSrc pull --ff-only }
  & docker build -t $Etl $EtlSrc
  if ($LASTEXITCODE -ne 0) { Fail "could not build $Etl" }
}

# ---------------------------------------------------------------- 5. start + wait
Say "Starting the stack"
DC up -d
if ($LASTEXITCODE -ne 0) { Fail "docker compose up" }

Say "Waiting until every container is healthy (max 6 min)"
$deadline = (Get-Date).AddMinutes(6)
do {
  Start-Sleep -Seconds 10
  $rows = DC ps -a --format "{{.Service}}|{{.State}}|{{.Health}}" | Where-Object { $_ }
  $bad = $rows | Where-Object { $p = $_ -split '\|'; ($p[1] -ne "running" -and $p[1] -ne "exited") -or $p[2] -eq "starting" -or $p[2] -eq "unhealthy" }
  $exited = $rows | Where-Object { ($_ -split '\|')[1] -eq "exited" } | ForEach-Object { ($_ -split '\|')[0] }
  Write-Host ("  {0} containers, {1} not ready yet" -f @($rows).Count, @($bad).Count)
} while (@($bad).Count -gt 0 -and (Get-Date) -lt $deadline)
DC ps --format "table {{.Service}}\t{{.State}}\t{{.Health}}" | Out-File (Join-Path $Results "containers.txt")
if (@($bad).Count -gt 0) { Say ("Still not ready: " + (($bad | ForEach-Object { ($_ -split '\|')[0] }) -join ", ")) }
if ($exited) { Say ("Exited (one-shot jobs are fine): " + ($exited -join ", ")) }

$ok = $false
foreach ($i in 1..18) {
  try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 http://localhost:8080/health; if ($r.StatusCode -eq 200) { $ok = $true; break } } catch {}
  Start-Sleep -Seconds 5
}
if (-not $ok) { Fail "the gateway does not answer on http://localhost:8080/health" }
Say "Gateway is live. Giving the services 30 s to register in Service Discovery"
Start-Sleep -Seconds 30

# ---------------------------------------------------------------- 6. newman
$EnvCur = Join-Path $Results "env-state.json"
'{"name":"run","values":[]}' | Out-File -Encoding ascii $EnvCur
function Newman([string]$Name, [string[]]$Folders, [string]$Phase) {
  Say "Postman: $Name"
  $json = Join-Path $Results "$Name.json"
  $args2 = @("run", $Coll, "-e", $EnvCur, "--export-environment", $EnvCur, "--env-var", "adminKey=$AdminKey",
             "--env-var", "phase=$Phase", "--reporters", "cli,json", "--reporter-json-export", $json, "--timeout-request", "30000")
  foreach ($f in $Folders) { $args2 += @("--folder", $f) }
  & npx -y newman@6 @args2
}

Newman "grades-1-4" @("Grade 1", "Grade 2", "Grade 3", "Grade 4") ""

Newman "grade-5-before" @("Grade 5") "before"
$Primary = (Invoke-RestMethod -TimeoutSec 5 http://localhost:8008/status).primary
if (-not $Primary) { $Primary = "resource-db-1" }
Say "Grade 5: docker stop $Primary (the primary), waiting 25 s for the failover"
DC stop $Primary
Start-Sleep -Seconds 25
DC logs --tail 15 resource-db | Out-File (Join-Path $Results "failover-router.log")
Newman "grade-5-after" @("Grade 5") "after"

Newman "grade-6" @("Grade 6") ""

Newman "grade-7-before" @("Grade 7") "before"
Say "Grade 7: docker stop cache-2"
DC stop cache-2
Start-Sleep -Seconds 3
Newman "grade-7-after" @("Grade 7") "after"
Say "Grade 7: docker start cache-2"
DC start cache-2

Newman "grade-9" @("Grade 9") ""

# Grade 9, the craft saga (Gabriel): a craft that completes, then one compensated with Player stopped
Newman "grade-9-craft-before" @("Grade 9 - craft saga (Gabriel)") "before"
Say "Grade 9 craft: docker compose stop player-service, waiting 15 s for Service Discovery to drop it"
DC stop player-service
Start-Sleep -Seconds 15
Newman "grade-9-craft-after" @("Grade 9 - craft saga (Gabriel)") "after"
Say "Grade 9 craft: docker compose start player-service"
DC start player-service
Newman "grade-10" @("Grade 10") ""

# ---------------------------------------------------------------- 7. put the old primary back as a standby
Say "Re-cloning $Primary as a standby (the old primary is fenced on purpose)"
DC rm -sf $Primary
docker volume ls -q | Where-Object { $_ -like "*_$Primary-data" } | ForEach-Object { & docker volume rm $_ *> $null }
DC up -d --no-deps $Primary

# ---------------------------------------------------------------- 8. summary
$sum = @()
Remove-Item $EnvCur -ErrorAction SilentlyContinue
$totalA = 0; $totalF = 0
Get-ChildItem $Results -Filter "grade*.json" | Sort-Object Name | ForEach-Object {
  $j = Get-Content $_.FullName -Raw | ConvertFrom-Json
  $s = $j.run.stats
  $totalA += $s.assertions.total; $totalF += $s.assertions.failed
  $sum += ("{0,-16} requests {1,3}  assertions {2,3}  failed {3,3}" -f $_.BaseName, $s.requests.total, $s.assertions.total, $s.assertions.failed)
  foreach ($f in $j.run.failures) { $sum += ("    FAIL  {0}  ->  {1}: {2}" -f $f.source.name, $f.error.test, $f.error.message) }
}
$sum += ""; $sum += ("TOTAL assertions {0}, failed {1}" -f $totalA, $totalF)
$sum | Out-File (Join-Path $Results "summary.txt")
$sum | ForEach-Object { Write-Host $_ }
Say "Done. Results in $Results (summary.txt, run.log, containers.txt, one JSON per run)"
Stop-Transcript | Out-Null
