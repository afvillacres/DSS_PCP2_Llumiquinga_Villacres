<#
.SYNOPSIS
  Pruebas de integridad de Órdenes (sección 3 del enunciado):
    - creación válida,
    - rechazos por falta de autorización y por datos inválidos,
    - aplicación directa de restricciones de la base de datos,
    - reversión de una transacción ante un fallo,
  verificando el ESTADO FINAL de order_db después de cada operación
  rechazada (cantidad de pedidos, ítems y eventos de auditoría).

.DESCRIPTION
  Compatible con Windows PowerShell 5.1 y PowerShell 7 (Linux / CI).
  Requiere el stack levantado con docker compose.

  Ejemplo:
    ./scripts/integrity-test.ps1
    ./scripts/integrity-test.ps1 -BaseUrlProducts http://localhost:18000 -BaseUrlOrders http://localhost:18001
#>
param(
    [string]$BaseUrlUsers = 'http://localhost:3001',
    [string]$BaseUrlProducts = 'http://localhost:8000',
    [string]$BaseUrlOrders = 'http://localhost:8001',
    [string]$Password = 'ClaveSegura2026!',
    [string]$OwnerDbUser = 'order_user',
    [string]$AppDbUser = 'orders_app',
    [string]$DbName = 'order_db'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$composeFile = Join-Path $repoRoot 'compose.yaml'
$loginScript = Join-Path $PSScriptRoot 'login.ps1'
$script:failures = 0
$script:passes = 0

function Write-Pass([string]$Name) { $script:passes++; Write-Host "PASS  $Name" -ForegroundColor Green }
function Write-Fail([string]$Name, [string]$Detail) {
    $script:failures++
    Write-Host "FAIL  $Name" -ForegroundColor Red
    if ($Detail) { Write-Host "      $Detail" }
}

# ---------------------------------------------------------------- base de datos
function Invoke-Psql([string]$User, [string]$Sql) {
    # SQL por la entrada estándar; stderr unido a stdout dentro del contenedor
    $cmd = "psql -v ON_ERROR_STOP=1 -U $User -d $DbName -tA 2>&1; echo EXIT=`$?"
    $out = $Sql | & docker compose -f $composeFile --project-directory $repoRoot exec -T orders-db sh -c $cmd
    return ($out -join "`n")
}

function Get-DbState {
    $out = Invoke-Psql -User $OwnerDbUser -Sql "SELECT (SELECT count(*) FROM orders) || ',' || (SELECT count(*) FROM order_items) || ',' || (SELECT count(*) FROM order_audit);"
    $line = ($out -split "`n" | Where-Object { $_ -match '^\d+,\d+,\d+$' } | Select-Object -First 1)
    if (-not $line) { throw "No se pudo leer el estado de order_db: $out" }
    $p = $line.Split(',')
    return [pscustomobject]@{ Orders = [int]$p[0]; Items = [int]$p[1]; Audit = [int]$p[2] }
}

function Format-State($s) { return "pedidos=$($s.Orders) items=$($s.Items) auditoria=$($s.Audit)" }

function Get-OrderStatus([string]$OrderId) {
    $out = Invoke-Psql -User $OwnerDbUser -Sql "SELECT status FROM orders WHERE id = '$OrderId';"
    return (($out -split "`n" | Where-Object { $_ -match '^[A-Z]+$' } | Select-Object -First 1))
}

# ---------------------------------------------------------------- API
function Invoke-Api([string]$Method, [string]$Url, [string]$Token, [string]$Body) {
    $headers = @{}
    if ($Token) { $headers['Authorization'] = "Bearer $Token" }
    $params = @{ Method = $Method; Uri = $Url; Headers = $headers; ContentType = 'application/json' }
    if ($Body) { $params['Body'] = [System.Text.Encoding]::UTF8.GetBytes($Body) }
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        $r = Invoke-WebRequest @params -SkipHttpErrorCheck
        return [pscustomobject]@{ Status = [int]$r.StatusCode; Content = "$($r.Content)" }
    }
    try {
        $r = Invoke-WebRequest @params -UseBasicParsing
        return [pscustomobject]@{ Status = [int]$r.StatusCode; Content = "$($r.Content)" }
    } catch {
        $resp = $_.Exception.Response
        if (-not $resp) { throw }
        return [pscustomobject]@{ Status = [int]$resp.StatusCode; Content = "$($_.ErrorDetails.Message)" }
    }
}

function Get-Token([string]$Identifier) {
    $out = & $loginScript -Identifier $Identifier -Password $Password -BaseUrl $BaseUrlUsers 6>$null
    $token = ("$($out | Select-Object -Last 1)").Trim()
    if (-not $token -or $token.Length -lt 20) { throw "No se pudo iniciar sesión como $Identifier" }
    return $token
}

# Rechazo HTTP + verificación del estado final de order_db
function Test-Rejected([string]$Name, [int]$Expected, [scriptblock]$Action) {
    $before = Get-DbState
    $resp = & $Action
    $after = Get-DbState
    $same = ($before.Orders -eq $after.Orders) -and ($before.Items -eq $after.Items) -and ($before.Audit -eq $after.Audit)
    if ($resp.Status -ne $Expected) {
        Write-Fail $Name "HTTP $($resp.Status), se esperaba $Expected. $($resp.Content)"
    } elseif (-not $same) {
        Write-Fail $Name "El estado de la BD cambió: antes [$(Format-State $before)] después [$(Format-State $after)]"
    } else {
        Write-Pass "$Name -> HTTP $Expected; BD sin cambios [$(Format-State $after)]"
    }
}

# ====================================================================== inicio
Write-Host ''
Write-Host '== Preparación =='
$client = Get-Token 'mgomez'
$admin = Get-Token 'jperez'
$operator = Get-Token 'amendoza'
$multi = Get-Token 'cvega'
Write-Host 'Sesiones 2FA: mgomez (CLIENTE), jperez (ADMIN), amendoza (OPERADOR), cvega (CLIENTE+OPERADOR)'

$catalog = (Invoke-Api GET "$BaseUrlProducts/api/v1/products/?page=1&limit=50" $client $null).Content | ConvertFrom-Json
$product = $catalog | Where-Object { $_.estado -eq $true -and [int]$_.stock -ge 2 } | Sort-Object { [int]$_.stock } -Descending | Select-Object -First 1
if (-not $product) { Write-Fail 'Producto disponible para las pruebas' 'No hay productos activos con stock'; exit 1 }
Write-Host "Producto de prueba: $($product.sku) (stock $($product.stock), precio $($product.precio_venta))"
$validBody = '{"items":[{"product_id":"' + $product.id + '","quantity":1}],"observacion":"Prueba de integridad"}'

# ---------------------------------------------------------------- 1. creación válida
Write-Host ''
Write-Host '== 1. Creación válida =='
$before = Get-DbState
$created = Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $client $validBody
$after = Get-DbState
$order = $null
if ($created.Status -eq 201) { $order = $created.Content | ConvertFrom-Json }
if ($order -and ($after.Orders -eq $before.Orders + 1) -and ($after.Items -eq $before.Items + 1)) {
    Write-Pass "Cliente crea pedido -> HTTP 201, estado $($order.status), total $($order.total); BD +1 pedido +1 item [$(Format-State $after)]"
} else {
    Write-Fail 'Creación válida' "HTTP $($created.Status); antes [$(Format-State $before)] después [$(Format-State $after)] $($created.Content)"
}
$orderStatus = Get-OrderStatus $order.id
if ($orderStatus -eq 'PENDIENTE') { Write-Pass "El pedido quedó persistido en order_db con estado PENDIENTE" }
else { Write-Fail 'Pedido persistido' "estado en BD: '$orderStatus'" }

# ---------------------------------------------------------------- 2. falta de autorización
Write-Host ''
Write-Host '== 2. Rechazos por falta de autorización (estado final verificado) =='
Test-Rejected 'Sin token crea pedido' 401 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $null $validBody }
Test-Rejected 'ADMIN crea pedido' 403 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $admin $validBody }
Test-Rejected 'OPERADOR crea pedido' 403 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $operator $validBody }
Test-Rejected 'CLIENTE aprueba un pedido' 403 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/$($order.id)/approve" $client '{"comment":"intento"}' }
if ((Get-OrderStatus $order.id) -eq 'PENDIENTE') { Write-Pass 'Tras el intento del CLIENTE, el pedido sigue PENDIENTE' }
else { Write-Fail 'Estado del pedido tras aprobación no autorizada' (Get-OrderStatus $order.id) }

$multiOrder = (Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $multi $validBody).Content | ConvertFrom-Json
Test-Rejected 'Multirrol (CLIENTE+OPERADOR) aprueba su propio pedido' 403 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/$($multiOrder.id)/approve" $multi '{"comment":"autoaprobacion"}' }
if ((Get-OrderStatus $multiOrder.id) -eq 'PENDIENTE') { Write-Pass 'Tras la autoaprobación rechazada, el pedido del multirrol sigue PENDIENTE' }
else { Write-Fail 'Estado del pedido del multirrol' (Get-OrderStatus $multiOrder.id) }

# ---------------------------------------------------------------- 3. datos inválidos
Write-Host ''
Write-Host '== 3. Rechazos por datos inválidos (estado final verificado) =='
Test-Rejected 'Precio enviado por el cliente (unit_price)' 422 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $client ('{"items":[{"product_id":"' + $product.id + '","quantity":1,"unit_price":0.01}]}') }
Test-Rejected 'Cantidad 0' 422 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $client ('{"items":[{"product_id":"' + $product.id + '","quantity":0}]}') }
Test-Rejected 'Pedido sin ítems' 422 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $client '{"items":[]}' }
Test-Rejected 'product_id con formato inválido' 422 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $client '{"items":[{"product_id":"no-es-uuid","quantity":1}]}' }
$ghost = [guid]::NewGuid().ToString()
Test-Rejected 'Un producto válido + uno inexistente (sin registros parciales)' 404 { Invoke-Api POST "$BaseUrlOrders/api/v1/orders/" $client ('{"items":[{"product_id":"' + $product.id + '","quantity":1},{"product_id":"' + $ghost + '","quantity":1}]}') }

# ---------------------------------------------------------------- 4. restricciones directas
Write-Host ''
Write-Host "== 4. Restricciones aplicadas directamente en PostgreSQL (cuenta $AppDbUser) =="
function Test-DbConstraint([string]$Name, [string]$Sql, [string]$Pattern) {
    $before = Get-DbState
    $out = Invoke-Psql -User $AppDbUser -Sql $Sql
    $after = Get-DbState
    $same = ($before.Orders -eq $after.Orders) -and ($before.Items -eq $after.Items) -and ($before.Audit -eq $after.Audit)
    if ($out -match 'EXIT=0') { Write-Fail $Name "PostgreSQL aceptó la operación: $Sql" }
    elseif ($out -notmatch $Pattern) { Write-Fail $Name $out }
    elseif (-not $same) { Write-Fail $Name "El estado cambió: [$(Format-State $before)] -> [$(Format-State $after)]" }
    else { Write-Pass "$Name -> rechazado por PostgreSQL; BD sin cambios [$(Format-State $after)]" }
}
Test-DbConstraint 'INSERT de ítem con cantidad 0 (CHECK chk_order_items_quantity)' `
    "INSERT INTO order_items (id, order_id, product_id, product_sku, product_name, unit_price, quantity, subtotal) VALUES (gen_random_uuid(), '$($order.id)', gen_random_uuid(), 'PROD-X', 'Prueba', 10.00, 0, 0.00);" `
    'chk_order_items_quantity'
Test-DbConstraint 'INSERT de ítem para un pedido inexistente (FOREIGN KEY)' `
    "INSERT INTO order_items (id, order_id, product_id, product_sku, product_name, unit_price, quantity, subtotal) VALUES (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), 'PROD-X', 'Prueba', 10.00, 1, 10.00);" `
    'foreign key|llave foránea|no existe'
Test-DbConstraint 'INSERT de pedido con rol ADMIN (CHECK chk_orders_customer_role)' `
    "INSERT INTO orders (id, customer_id, customer_email, customer_role, status, total, currency) VALUES (gen_random_uuid(), gen_random_uuid(), 'admin@correo.com', 'ADMIN', 'PENDIENTE', 10.00, 'USD');" `
    'chk_orders_customer_role'

# ---------------------------------------------------------------- 5. reversión de transacción
Write-Host ''
Write-Host '== 5. Reversión de transacciones ante un fallo =='
function Test-Rollback([string]$Name, [string]$Marker, [string]$Sql, [string]$Pattern) {
    $before = Get-DbState
    $out = Invoke-Psql -User $AppDbUser -Sql $Sql
    $after = Get-DbState
    $left = Invoke-Psql -User $OwnerDbUser -Sql "SELECT count(*) FROM orders WHERE observacion = '$Marker';"
    $remaining = ($left -split "`n" | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1)
    $same = ($before.Orders -eq $after.Orders) -and ($before.Items -eq $after.Items) -and ($before.Audit -eq $after.Audit)
    if ($out -match 'EXIT=0') { Write-Fail $Name 'La transacción se confirmó y no debía' }
    elseif ($out -notmatch $Pattern) { Write-Fail $Name $out }
    elseif ($remaining -ne '0' -or -not $same) {
        Write-Fail $Name "Quedaron registros parciales: pedidos con la marca=$remaining; [$(Format-State $before)] -> [$(Format-State $after)]"
    } else {
        Write-Pass "$Name -> ROLLBACK completo: 0 pedidos, 0 ítems y 0 eventos de auditoría persistidos [$(Format-State $after)]"
    }
}

$m1 = 'ROLLBACK-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Test-Rollback 'Pedido + ítem inválido en la misma transacción' $m1 @"
BEGIN;
INSERT INTO orders (id, customer_id, customer_email, customer_role, status, total, currency, observacion)
VALUES (gen_random_uuid(), gen_random_uuid(), 'rollback@correo.com', 'CLIENTE', 'PENDIENTE', 10.00, 'USD', '$m1');
INSERT INTO order_items (id, order_id, product_id, product_sku, product_name, unit_price, quantity, subtotal)
SELECT gen_random_uuid(), id, gen_random_uuid(), 'PROD-X', 'Prueba', 10.00, 0, 0.00 FROM orders WHERE observacion = '$m1';
COMMIT;
"@ 'chk_order_items_quantity'

$m2 = 'ROLLBACK-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Test-Rollback 'Total que no coincide con los ítems (falla al hacer COMMIT)' $m2 @"
BEGIN;
INSERT INTO orders (id, customer_id, customer_email, customer_role, status, total, currency, observacion)
VALUES (gen_random_uuid(), gen_random_uuid(), 'rollback@correo.com', 'CLIENTE', 'PENDIENTE', 999.99, 'USD', '$m2');
INSERT INTO order_items (id, order_id, product_id, product_sku, product_name, unit_price, quantity, subtotal)
SELECT gen_random_uuid(), id, gen_random_uuid(), 'PROD-X', 'Prueba', 10.00, 1, 10.00 FROM orders WHERE observacion = '$m2';
COMMIT;
"@ 'total|suma|subtotal'

$m3 = 'ROLLBACK-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
Test-Rollback 'Pedido sin ítems (falla al hacer COMMIT)' $m3 @"
BEGIN;
INSERT INTO orders (id, customer_id, customer_email, customer_role, status, total, currency, observacion)
VALUES (gen_random_uuid(), gen_random_uuid(), 'rollback@correo.com', 'CLIENTE', 'PENDIENTE', 10.00, 'USD', '$m3');
COMMIT;
"@ 'item|ítem|items'

Write-Host ''
if ($script:failures -gt 0) {
    Write-Host "RESULTADO: $script:failures prueba(s) fallaron ($script:passes OK)" -ForegroundColor Red
    exit 1
}
Write-Host "RESULTADO: TODAS LAS PRUEBAS DE INTEGRIDAD PASARON ($script:passes)" -ForegroundColor Green
exit 0
