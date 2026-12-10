<#
.SYNOPSIS
  Pruebas de los principios de seguridad: mínimo privilegio en la BD de
  Órdenes y correlación (X-Request-Id) sin secretos en los logs.

.DESCRIPTION
  Compatible con Windows PowerShell 5.1 y PowerShell 7 (Linux / CI).
  Requiere el stack levantado con docker compose.

  Ejemplo:
    ./scripts/security-principles-test.ps1
    ./scripts/security-principles-test.ps1 -BaseUrlOrders http://localhost:8101
#>
param(
    [string]$BaseUrlOrders = 'http://localhost:8001',
    [string]$AppDbUser = 'orders_app',
    [string]$OwnerDbUser = 'order_user',
    [string]$DbName = 'order_db'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$composeFile = Join-Path $repoRoot 'docker-compose.yml'
$script:failures = 0
$script:passes = 0

function Write-Pass([string]$Name) { $script:passes++; Write-Host "PASS  $Name" -ForegroundColor Green }
function Write-Fail([string]$Name, [string]$Detail) {
    $script:failures++
    Write-Host "FAIL  $Name" -ForegroundColor Red
    if ($Detail) { Write-Host "      $Detail" }
}

function Invoke-Psql([string]$User, [string]$Sql) {
    # El SQL viaja por la entrada estándar (PS 5.1 elimina comillas internas en
    # los argumentos de programas externos) y stderr se une a stdout dentro del
    # contenedor, así funciona igual en Windows PowerShell 5.1 y PowerShell 7.
    $cmd = "psql -v ON_ERROR_STOP=1 -U $User -d $DbName -tA 2>&1; echo EXIT=`$?"
    $out = $Sql | & docker compose -f $composeFile --project-directory $repoRoot exec -T orders-db sh -c $cmd
    return ($out -join "`n")
}

function Test-Denied([string]$Name, [string]$Sql) {
    $out = Invoke-Psql -User $AppDbUser -Sql $Sql
    if ($out -match 'EXIT=0') {
        Write-Fail $Name "La cuenta $AppDbUser pudo ejecutar: $Sql"
    } elseif ($out -match 'permission denied|must be owner|debe ser dueño|permiso denegado') {
        Write-Pass $Name
    } else {
        Write-Fail $Name $out
    }
}

Write-Host ''
Write-Host '== Mínimo privilegio en order_db =='

$out = Invoke-Psql -User $OwnerDbUser -Sql "SELECT rolsuper::text || ',' || rolcreatedb::text || ',' || rolcreaterole::text FROM pg_roles WHERE rolname = '$AppDbUser'"
if ($out -match 'false,false,false') { Write-Pass "Cuenta $AppDbUser existe sin SUPERUSER, CREATEDB ni CREATEROLE" }
else { Write-Fail "Cuenta $AppDbUser sin privilegios administrativos" $out }

$out = Invoke-Psql -User $AppDbUser -Sql 'SELECT count(*) FROM orders'
if ($out -match 'EXIT=0') { Write-Pass "$AppDbUser puede leer pedidos (lo que el servicio necesita)" }
else { Write-Fail "$AppDbUser puede leer pedidos" $out }

Test-Denied "$AppDbUser NO puede borrar pedidos (DELETE)"            'DELETE FROM orders'
Test-Denied "$AppDbUser NO puede vaciar la auditoría (TRUNCATE)"     'TRUNCATE order_audit'
Test-Denied "$AppDbUser NO puede borrar tablas (DROP)"               'DROP TABLE order_items'
Test-Denied "$AppDbUser NO puede crear tablas (CREATE)"              'CREATE TABLE intruso (id int)'
Test-Denied "$AppDbUser NO puede desactivar triggers (ALTER TABLE)"  'ALTER TABLE orders DISABLE TRIGGER ALL'
Test-Denied "$AppDbUser NO puede modificar ítems (UPDATE order_items)" 'UPDATE order_items SET quantity = quantity'

# El servicio realmente atiende con la cuenta limitada
try { Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrlOrders/api/v1/orders/" -Method Get -ErrorAction SilentlyContinue | Out-Null } catch {}
$out = Invoke-Psql -User $OwnerDbUser -Sql "SELECT string_agg(DISTINCT usename, ',') FROM pg_stat_activity WHERE datname = '$DbName' AND application_name <> 'psql'"
$startLog = (& docker compose -f $composeFile --project-directory $repoRoot logs --no-log-prefix orders-service 2>&1) -join "`n"
if ($out -match $AppDbUser) { Write-Pass "order-service está conectado a la BD como $AppDbUser" }
elseif ($startLog -match [regex]::Escape("cuenta limitada '$AppDbUser'")) {
    # Recién levantado puede no haber conexiones abiertas todavía: se confirma
    # con el mensaje de arranque del servicio.
    Write-Pass "order-service atiende con la cuenta $AppDbUser (confirmado en su arranque)"
}
else { Write-Fail "order-service usa la cuenta $AppDbUser" $out }

Write-Host ''
Write-Host '== Correlación (X-Request-Id) y logs sin secretos =='

$requestId = 'prueba-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
$fakeToken = 'eyJ.secreto.' + [guid]::NewGuid().ToString('N')
$status = $null
$header = $null
$headers = @{ 'X-Request-Id' = $requestId; 'Authorization' = "Bearer $fakeToken" }
if ($PSVersionTable.PSVersion.Major -ge 7) {
    # PowerShell 7: leer también respuestas de error (401) sin excepción
    $resp = Invoke-WebRequest -Uri "$BaseUrlOrders/api/v1/orders/" -Method Get -Headers $headers -SkipHttpErrorCheck
    $status = [int]$resp.StatusCode
    $header = ($resp.Headers['X-Request-Id'] -join ',')
} else {
    # Windows PowerShell 5.1: la respuesta de error llega en la excepción
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrlOrders/api/v1/orders/" -Method Get -Headers $headers
        $status = [int]$resp.StatusCode
        $header = $resp.Headers['X-Request-Id']
    } catch {
        $r = $_.Exception.Response
        if ($r) {
            $status = [int]$r.StatusCode
            $header = $r.Headers['X-Request-Id']
        }
    }
}
if ("$header" -eq $requestId) { Write-Pass "La respuesta devuelve el mismo X-Request-Id (HTTP $status)" }
else { Write-Fail 'La respuesta devuelve el X-Request-Id' "recibido='$header'" }

Start-Sleep -Seconds 1
$logs = (& docker compose -f $composeFile --project-directory $repoRoot logs --no-log-prefix --tail 400 orders-service 2>&1) -join "`n"
if ($logs -match [regex]::Escape($requestId)) { Write-Pass 'El request_id queda registrado en el log estructurado de Órdenes' }
else { Write-Fail 'request_id en logs de Órdenes' 'No se encontró' }
if ($logs -match [regex]::Escape($fakeToken)) { Write-Fail 'Los logs NO contienen el token' 'El token apareció en los logs' }
else { Write-Pass 'Los logs NO contienen el token enviado' }

Write-Host ''
if ($script:failures -gt 0) {
    Write-Host "RESULTADO: $script:failures prueba(s) fallaron ($script:passes OK)" -ForegroundColor Red
    exit 1
}
Write-Host "RESULTADO: TODAS LAS PRUEBAS PASARON ($script:passes)" -ForegroundColor Green
exit 0
