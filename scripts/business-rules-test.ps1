#requires -Version 5.1
<#
.SYNOPSIS
    Pruebas complementarias de reglas de negocio de SecureShop.

.DESCRIPTION
    Cubre casos que complementan a smoke-test.ps1:
      - manipulacion de precios/totales en el DTO (422);
      - precio copiado desde el microservicio de Productos;
      - operador con CRUD completo de productos;
      - operador bloqueado en todos los endpoints de Usuarios;
      - usuario multirol no puede aprobar su propio pedido;
      - cliente no puede leer pedidos ajenos;
      - inmutabilidad adicional en PostgreSQL.

    Requiere el stack levantado:
        docker compose up --build -d

.EXAMPLE
    ./scripts/business-rules-test.ps1

.EXAMPLE
    ./scripts/business-rules-test.ps1 -BaseUrlOrders http://localhost:8101
#>
[CmdletBinding()]
param(
    [string]$BaseUrlUsers = 'http://localhost:3001',
    [string]$BaseUrlProducts = 'http://localhost:8000',
    [string]$BaseUrlOrders = 'http://localhost:8001',
    [string]$Password = 'ClaveSegura2026!'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$script:Failures = New-Object System.Collections.Generic.List[string]

function Write-Pass([string]$Name) { Write-Host "PASS  $Name" -ForegroundColor Green }
function Write-Fail([string]$Name, [string]$Detail) {
    $script:Failures.Add("$Name -> $Detail") | Out-Null
    Write-Host "FAIL  $Name -> $Detail" -ForegroundColor Red
}

function Invoke-Api {
    param([string]$Method, [string]$Url, [string]$Token, $Body = $null)
    $headers = @{}
    if ($Token) { $headers.Authorization = "Bearer $Token" }
    $parameters = @{ Method = $Method; Uri = $Url; Headers = $headers }
    if ($null -ne $Body) {
        $parameters.ContentType = 'application/json'
        $parameters.Body = ($Body | ConvertTo-Json -Depth 8 -Compress)
    }
    return Invoke-RestMethod @parameters
}

function Get-Status($ErrorRecord) {
    try {
        if ($ErrorRecord.Exception.Response) { return [int]$ErrorRecord.Exception.Response.StatusCode }
    } catch { }
    return 0
}

function Test-Status {
    param([string]$Name, [scriptblock]$Action, [int]$Expected)
    try {
        & $Action | Out-Null
        Write-Fail $Name "Se esperaba HTTP $Expected pero la operacion tuvo exito"
    } catch {
        $actual = Get-Status $_
        if ($actual -eq $Expected) { Write-Pass $Name }
        else { Write-Fail $Name "Se esperaba HTTP $Expected, se obtuvo $actual. $($_.Exception.Message)" }
    }
}

function Invoke-Db {
    param([string]$Service, [string]$Database, [string]$User, [string]$Sql)
    # psql escribe los rechazos esperados en stderr; con ErrorActionPreference=Stop
    # PowerShell 5.1 lo convertiria en error terminante.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & docker compose -f (Join-Path $repoRoot 'compose.yaml') --project-directory $repoRoot exec -T $Service `
            psql -U $User -d $Database -v ON_ERROR_STOP=1 -tAc $Sql 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Output = ((($output | ForEach-Object { "$_" }) -join "`n") -replace '\$argon2(id|i|d)\$v=\d+\$[a-z0-9=,]+(\$[^,\s)]*)*', '[hash-oculto]') }
}

function Test-DbReject {
    param([string]$Name, [string]$Service, [string]$Database, [string]$User, [string]$Sql)
    $result = Invoke-Db -Service $Service -Database $Database -User $User -Sql $Sql
    if ($result.ExitCode -eq 0) { Write-Fail $Name 'PostgreSQL acepto una operacion que debia rechazar' }
    else {
        Write-Pass $Name
        Write-Host "      DB: $(($result.Output -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1))" -ForegroundColor DarkGray
    }
}

# ------------------------------------------------------------------
# Tokens (login de dos pasos con 2FA)
# ------------------------------------------------------------------
$clientToken = & "$PSScriptRoot/login.ps1" -Identifier 'mgomez' -Password $Password -BaseUrl $BaseUrlUsers
$multiToken = & "$PSScriptRoot/login.ps1" -Identifier 'cvega' -Password $Password -BaseUrl $BaseUrlUsers
$operatorToken = & "$PSScriptRoot/login.ps1" -Identifier 'amendoza' -Password $Password -BaseUrl $BaseUrlUsers

$me = Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/auth/me" -Token $clientToken
$multiMe = Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/auth/me" -Token $multiToken
Write-Host "Multirol cvega roles: $($multiMe.roles -join ',')" -ForegroundColor Cyan

# ------------------------------------------------------------------
# Producto disponible
# ------------------------------------------------------------------
$products = Invoke-Api -Method Get -Url "$BaseUrlProducts/api/v1/products/?page=1&limit=20" -Token $clientToken
$product = $products | Where-Object { $_.estado -eq $true -and $_.stock -gt 0 } | Select-Object -First 1
$price = [decimal]$product.precio_venta

# ------------------------------------------------------------------
# 1. Manipulacion de precio / total en el pedido
# ------------------------------------------------------------------
Write-Host "`n=== Manipulacion de precios en el pedido ===" -ForegroundColor Cyan

Test-Status -Name 'DTO rechaza unit_price enviado por el cliente (422)' -Expected 422 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $clientToken -Body @{
        items = @(@{ product_id = $product.id; quantity = 1; unit_price = 0.01 })
    }
}

Test-Status -Name 'DTO rechaza total enviado por el cliente (422)' -Expected 422 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $clientToken -Body @{
        items = @(@{ product_id = $product.id; quantity = 1 })
        total = 0.01
    }
}

$order = Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $clientToken -Body @{
    items = @(@{ product_id = $product.id; quantity = 2 })
    observacion = 'Prueba de copia de precio'
}
$line = $order.items[0]
if ([decimal]$line.unit_price -eq $price -and [decimal]$line.subtotal -eq ($price * 2) -and [decimal]$order.total -eq ($price * 2)) {
    Write-Pass "Precio/total copiados del catalogo (unit=$($line.unit_price) total=$($order.total))"
} else {
    Write-Fail 'Precio copiado del catalogo' "unit=$($line.unit_price) subtotal=$($line.subtotal) total=$($order.total) esperado=$price"
}

# ------------------------------------------------------------------
# 2. Multirol: crear como cliente, no aprobar lo propio
# ------------------------------------------------------------------
Write-Host "`n=== Usuario multirol (CLIENTE + OPERADOR) ===" -ForegroundColor Cyan

$multiOrder = Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $multiToken -Body @{
    items = @(@{ product_id = $product.id; quantity = 1 })
    observacion = 'Pedido del usuario multirol'
}
if ($multiOrder.status -eq 'PENDIENTE') { Write-Pass 'Multirol usa su rol CLIENTE para crear un pedido' }
else { Write-Fail 'Multirol crea pedido' "Estado: $($multiOrder.status)" }

Test-Status -Name 'Multirol NO puede aprobar su propio pedido (403)' -Expected 403 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/$($multiOrder.id)/approve" -Token $multiToken -Body @{ comment = 'Autoaprobacion' }
}

$approved = Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/$($multiOrder.id)/approve" -Token $operatorToken -Body @{ comment = 'Aprobacion por otro operador' }
if ($approved.status -eq 'APROBADA') { Write-Pass 'Otro operador si puede aprobar el pedido del multirol' }
else { Write-Fail 'Otro operador aprueba' "Estado: $($approved.status)" }

# ------------------------------------------------------------------
# 3. Aislamiento de lectura
# ------------------------------------------------------------------
Write-Host "`n=== Aislamiento de lectura ===" -ForegroundColor Cyan

Test-Status -Name 'Cliente NO puede leer el pedido de otro cliente (403)' -Expected 403 -Action {
    Invoke-Api -Method Get -Url "$BaseUrlOrders/api/v1/orders/$($multiOrder.id)" -Token $clientToken
}

$myOrders = Invoke-Api -Method Get -Url "$BaseUrlOrders/api/v1/orders/?page=1&limit=100" -Token $clientToken
$foreign = @($myOrders | Where-Object { $_.customer_id -ne $me.userId })
if ($foreign.Count -eq 0) { Write-Pass 'Cliente solo lista sus propios pedidos' }
else { Write-Fail 'Cliente solo lista sus pedidos' "Encontrados $($foreign.Count) pedidos ajenos" }

# ------------------------------------------------------------------
# 4. Operador: CRUD de productos
# ------------------------------------------------------------------
Write-Host "`n=== Operador: CRUD de productos ===" -ForegroundColor Cyan

$sku = "OP-$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"
$created = Invoke-Api -Method Post -Url "$BaseUrlProducts/api/v1/products/" -Token $operatorToken -Body @{
    sku = $sku; nombre = 'Producto de prueba operador'; precio_venta = 15.50
    stock = 5; stock_minimo = 1; estado = $true
}
if ($created.id) { Write-Pass "Operador crea producto $sku" } else { Write-Fail 'Operador crea producto' 'Sin id' }

$updated = Invoke-Api -Method Patch -Url "$BaseUrlProducts/api/v1/products/$($created.id)" -Token $operatorToken -Body @{
    precio_venta = 19.99; stock = 7
}
if ([decimal]$updated.precio_venta -eq 19.99 -and [int]$updated.stock -eq 7) { Write-Pass 'Operador actualiza producto' }
else { Write-Fail 'Operador actualiza producto' "precio=$($updated.precio_venta) stock=$($updated.stock)" }

$deleted = Invoke-Api -Method Delete -Url "$BaseUrlProducts/api/v1/products/$($created.id)" -Token $operatorToken
if ($deleted.id) { Write-Pass 'Operador elimina producto' } else { Write-Fail 'Operador elimina producto' 'Sin id' }

Test-Status -Name 'Cliente NO puede eliminar productos (403)' -Expected 403 -Action {
    Invoke-Api -Method Delete -Url "$BaseUrlProducts/api/v1/products/$($product.id)" -Token $clientToken
}

# ------------------------------------------------------------------
# 5. Operador bloqueado en Usuarios
# ------------------------------------------------------------------
Write-Host "`n=== Operador bloqueado en Usuarios ===" -ForegroundColor Cyan

Test-Status -Name 'Operador NO puede crear usuarios (403)' -Expected 403 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlUsers/api/v1/users" -Token $operatorToken -Body @{
        cedula = '0912345678'; nombres = 'Intruso'; apellidos = 'Operador'
        fechaNacimiento = '1990-01-01'; email = 'intruso.operador@gmail.com'
        telefono = '0998765432'
    }
}

Test-Status -Name 'Operador NO puede listar roles (403)' -Expected 403 -Action {
    Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/roles?page=1&limit=10" -Token $operatorToken
}

Test-Status -Name 'Operador NO puede asignar roles (403)' -Expected 403 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlUsers/api/v1/user-roles" -Token $operatorToken -Body @{
        userId = $me.userId; roleId = '00000000-0000-4000-8000-000000000000'
    }
}

# ------------------------------------------------------------------
# 6. Defensa en profundidad adicional
# ------------------------------------------------------------------
Write-Host "`n=== Defensa en profundidad adicional ===" -ForegroundColor Cyan

Test-DbReject -Name 'BD: precio de item pendiente es inmutable' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "UPDATE order_items SET unit_price = 0.01 WHERE order_id = '$($order.id)';"
Test-DbReject -Name 'BD: customer_id del pedido es inmutable' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "UPDATE orders SET customer_id = gen_random_uuid() WHERE id = '$($order.id)';"
Test-DbReject -Name 'BD: TRUNCATE de auditoria de pedidos prohibido' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql 'TRUNCATE order_audit;'
Test-DbReject -Name 'BD: TRUNCATE de auditoria de usuarios prohibido' -Service 'users-db' -Database 'user_db' -User 'user_app' -Sql 'TRUNCATE audit_log;'

# ------------------------------------------------------------------
# Resumen
# ------------------------------------------------------------------
Write-Host "`n============================================" -ForegroundColor Cyan
if ($script:Failures.Count -eq 0) {
    Write-Host 'RESULTADO: TODAS LAS PRUEBAS COMPLEMENTARIAS PASARON' -ForegroundColor Green
    Write-Host '============================================' -ForegroundColor Cyan
    exit 0
}
Write-Host "RESULTADO: $($script:Failures.Count) PRUEBA(S) FALLARON" -ForegroundColor Red
foreach ($failure in $script:Failures) { Write-Host " - $failure" -ForegroundColor Red }
Write-Host '============================================' -ForegroundColor Cyan
exit 1
