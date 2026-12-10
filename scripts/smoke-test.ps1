#requires -Version 5.1
<#
.SYNOPSIS
    Prueba funcional end-to-end de SecureShop con los 3 microservicios.

.DESCRIPTION
    Verifica, contra el entorno levantado con docker compose:
      1. Salud de los 3 servicios.
      2. Login con 2FA de cliente, administrador y operador.
      3. Validacion DB: el administrador NO puede crear pedidos.
      4. El cliente crea un pedido y el operador lo aprueba.
      5. El operador NO puede usar el microservicio de Usuarios.
      6. El cliente NO puede gestionar productos.
      7. El administrador NO puede auto-asignarse roles.
      8. Un correo falso es rechazado en el registro publico.
      9. Defensa en profundidad: PostgreSQL rechaza manipulaciones directas.

    Requiere Docker Desktop en ejecucion y el stack levantado:
        docker compose up --build -d

.EXAMPLE
    ./scripts/smoke-test.ps1

.EXAMPLE
    ./scripts/smoke-test.ps1 -SkipDb
#>
[CmdletBinding()]
param(
    [string]$BaseUrlUsers = 'http://localhost:3001',
    [string]$BaseUrlProducts = 'http://localhost:8000',
    [string]$BaseUrlOrders = 'http://localhost:8001',
    [string]$Password = 'ClaveSegura2026!',
    [int]$HealthTimeoutSeconds = 120,
    [switch]$SkipDb
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$script:Failures = New-Object System.Collections.Generic.List[string]

function Write-Pass([string]$Name) {
    Write-Host "PASS  $Name" -ForegroundColor Green
}

function Write-Fail([string]$Name, [string]$Detail) {
    $message = "$Name -> $Detail"
    $script:Failures.Add($message) | Out-Null
    Write-Host "FAIL  $Name -> $Detail" -ForegroundColor Red
}

function Invoke-Api {
    param(
        [string]$Method,
        [string]$Url,
        [string]$Token,
        $Body = $null
    )

    $headers = @{}
    if ($Token) { $headers.Authorization = "Bearer $Token" }

    $parameters = @{
        Method  = $Method
        Uri     = $Url
        Headers = $headers
    }

    if ($null -ne $Body) {
        $parameters.ContentType = 'application/json'
        $parameters.Body = ($Body | ConvertTo-Json -Depth 8 -Compress)
    }

    return Invoke-RestMethod @parameters
}

function Get-ResponseStatus($ErrorRecord) {
    try {
        if ($ErrorRecord.Exception.Response) {
            return [int]$ErrorRecord.Exception.Response.StatusCode
        }
    } catch {
        return 0
    }
    return 0
}

function Test-HttpStatus {
    param(
        [string]$Name,
        [scriptblock]$Action,
        [int]$ExpectedStatus
    )

    try {
        & $Action | Out-Null
        Write-Fail $Name "Se esperaba HTTP $ExpectedStatus pero la operacion tuvo exito"
    } catch {
        $actual = Get-ResponseStatus $_
        if ($actual -eq $ExpectedStatus) {
            Write-Pass $Name
        } else {
            Write-Fail $Name "Se esperaba HTTP $ExpectedStatus, se obtuvo $actual. $($_.Exception.Message)"
        }
    }
}

function Wait-Health {
    param(
        [string]$Name,
        [string]$Url
    )

    $deadline = (Get-Date).AddSeconds($HealthTimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $response = Invoke-RestMethod -Method Get -Uri $Url -TimeoutSec 5
            if ($response.status -eq 'ok') {
                Write-Pass "Salud $Name"
                return
            }
        } catch {
            Start-Sleep -Seconds 2
        }
    }

    Write-Fail "Salud $Name" "No respondio $Url en $HealthTimeoutSeconds segundos"
}

function Invoke-Db {
    param(
        [string]$Service,
        [string]$Database,
        [string]$User,
        [string]$Sql
    )

    # Un rechazo esperado de PostgreSQL escribe en stderr. Con
    # $ErrorActionPreference = 'Stop', PowerShell 5.1 convierte ese stderr
    # de un comando nativo en un error terminante. Lo desactivamos solo
    # dentro de esta funcion para poder inspeccionar el codigo de salida.
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try {
        $output = & docker compose -f (Join-Path $repoRoot 'compose.yaml') --project-directory $repoRoot exec -T $Service `
            psql -U $User -d $Database -v ON_ERROR_STOP=1 -tAc $Sql 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        # Las evidencias nunca muestran hashes de contraseña (CWE-532)
        Output   = ((($output | ForEach-Object { "$_" }) -join "`n") -replace '\$argon2(id|i|d)\$v=\d+\$[a-z0-9=,]+(\$[^,\s)]*)*', '[hash-oculto]')
    }
}

function Test-DbReject {
    param(
        [string]$Name,
        [string]$Service,
        [string]$Database,
        [string]$User,
        [string]$Sql
    )

    $result = Invoke-Db -Service $Service -Database $Database -User $User -Sql $Sql

    if ($result.ExitCode -eq 0) {
        Write-Fail $Name 'PostgreSQL acepto una operacion que debia rechazar'
        return
    }

    $lastLine = ($result.Output -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
    Write-Pass $Name
    Write-Host "      DB: $lastLine" -ForegroundColor DarkGray
}

# ============================================================
# 1. SALUD
# ============================================================

Write-Host "`n=== 1. Salud de los servicios ===" -ForegroundColor Cyan
Wait-Health -Name 'users'    -Url "$BaseUrlUsers/api/v1/health"
Wait-Health -Name 'products' -Url "$BaseUrlProducts/health"
Wait-Health -Name 'orders'   -Url "$BaseUrlOrders/health"

# ============================================================
# 2. LOGIN CON 2FA
# ============================================================

Write-Host "`n=== 2. Login con 2FA ===" -ForegroundColor Cyan

$clientToken = $null
$adminToken = $null
$operatorToken = $null

try {
    $clientToken = & "$PSScriptRoot/login.ps1" -Identifier 'mgomez' -Password $Password -BaseUrl $BaseUrlUsers
    Write-Pass 'Login 2FA cliente (mgomez)'
} catch {
    Write-Fail 'Login 2FA cliente (mgomez)' $_.Exception.Message
}

try {
    $adminToken = & "$PSScriptRoot/login.ps1" -Identifier 'jperez' -Password $Password -BaseUrl $BaseUrlUsers
    Write-Pass 'Login 2FA administrador (jperez)'
} catch {
    Write-Fail 'Login 2FA administrador (jperez)' $_.Exception.Message
}

try {
    $operatorToken = & "$PSScriptRoot/login.ps1" -Identifier 'amendoza' -Password $Password -BaseUrl $BaseUrlUsers
    Write-Pass 'Login 2FA operador (amendoza)'
} catch {
    Write-Fail 'Login 2FA operador (amendoza)' $_.Exception.Message
}

if (-not $clientToken -or -not $adminToken -or -not $operatorToken) {
    Write-Host "`nNo se pudieron obtener todos los tokens. Abortando pruebas dependientes." -ForegroundColor Red
    exit 1
}

# ============================================================
# 3. PRODUCTOS
# ============================================================

Write-Host "`n=== 3. Catalogo de productos ===" -ForegroundColor Cyan

$products = $null
try {
    $products = Invoke-Api -Method Get -Url "$BaseUrlProducts/api/v1/products/?page=1&limit=20" -Token $clientToken
    if ($products.Count -gt 0) { Write-Pass 'Cliente lista productos' } else { Write-Fail 'Cliente lista productos' 'Lista vacia' }
} catch {
    Write-Fail 'Cliente lista productos' $_.Exception.Message
}

$product = $products | Where-Object { $_.estado -eq $true -and $_.stock -gt 0 } | Select-Object -First 1
if (-not $product) {
    Write-Fail 'Producto disponible' 'No hay producto activo con stock para crear pedidos'
    exit 1
}
Write-Pass "Producto elegido: $($product.sku) stock=$($product.stock) precio=$($product.precio_venta)"

Test-HttpStatus -Name 'Cliente NO puede crear productos (403)' -ExpectedStatus 403 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlProducts/api/v1/products/" -Token $clientToken -Body @{
        sku          = "HACK-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
        nombre       = 'Intento no permitido'
        precio_venta = 1.00
        stock        = 1
        stock_minimo = 0
        estado       = $true
    }
}

Test-HttpStatus -Name 'Administrador NO puede alterar precios/productos (403)' -ExpectedStatus 403 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlProducts/api/v1/products/" -Token $adminToken -Body @{
        sku          = "ADMIN-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
        nombre       = 'Precio alterado por admin'
        precio_venta = 0.01
        stock        = 1
        stock_minimo = 0
        estado       = $true
    }
}

# ============================================================
# 4. ORDENES
# ============================================================

Write-Host "`n=== 4. Ordenes: creacion, aprobacion y restricciones ===" -ForegroundColor Cyan

$orderBody = @{
    items       = @(@{ product_id = $product.id; quantity = 1 })
    observacion = 'Pedido creado por smoke-test'
}

$order = $null
try {
    $order = Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $clientToken -Body $orderBody
    if ($order.status -eq 'PENDIENTE' -and [decimal]$order.total -gt 0) {
        Write-Pass "Cliente crea pedido $($order.id) total=$($order.total) estado=$($order.status)"
    } else {
        Write-Fail 'Cliente crea pedido' "Respuesta inesperada: $($order | ConvertTo-Json -Compress)"
    }
} catch {
    Write-Fail 'Cliente crea pedido' $_.Exception.Message
}

if ($order) {
    Test-HttpStatus -Name 'Administrador NO puede crear pedidos (403)' -ExpectedStatus 403 -Action {
        Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $adminToken -Body $orderBody
    }

    Test-HttpStatus -Name 'Operador NO puede crear pedidos (403)' -ExpectedStatus 403 -Action {
        Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $operatorToken -Body $orderBody
    }

    Test-HttpStatus -Name 'Cliente NO puede aprobar pedidos (403)' -ExpectedStatus 403 -Action {
        Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/$($order.id)/approve" -Token $clientToken -Body @{ comment = 'Intento de autoaprobacion' }
    }

    try {
        $approved = Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/$($order.id)/approve" -Token $operatorToken -Body @{ comment = 'Aprobado por smoke-test' }
        if ($approved.status -eq 'APROBADA') {
            Write-Pass "Operador aprueba el pedido $($order.id)"
        } else {
            Write-Fail 'Operador aprueba pedido' "Estado inesperado: $($approved.status)"
        }
    } catch {
        Write-Fail 'Operador aprueba pedido' $_.Exception.Message
    }

    Test-HttpStatus -Name 'Administrador NO puede aprobar pedidos (403)' -ExpectedStatus 403 -Action {
        Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/$($order.id)/approve" -Token $adminToken -Body @{ comment = 'Intento de aprobacion' }
    }
}

# Pedido pendiente adicional para probar autoaprobacion directo en BD
$pendingOrder = $null
try {
    $pendingOrder = Invoke-Api -Method Post -Url "$BaseUrlOrders/api/v1/orders/" -Token $clientToken -Body @{
        items       = @(@{ product_id = $product.id; quantity = 1 })
        observacion = 'Pedido pendiente para prueba de BD'
    }
    Write-Pass "Pedido pendiente adicional $($pendingOrder.id)"
} catch {
    Write-Fail 'Pedido pendiente adicional' $_.Exception.Message
}

# ============================================================
# 5. AISLAMIENTO ENTRE MICROSERVICIOS
# ============================================================

Write-Host "`n=== 5. Separacion de responsabilidades ===" -ForegroundColor Cyan

Test-HttpStatus -Name 'Operador NO puede listar usuarios (403)' -ExpectedStatus 403 -Action {
    Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/users" -Token $operatorToken
}

Test-HttpStatus -Name 'Cliente NO puede listar usuarios (403)' -ExpectedStatus 403 -Action {
    Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/users" -Token $clientToken
}

Test-HttpStatus -Name 'Operador NO puede consultar la auditoria de usuarios (403)' -ExpectedStatus 403 -Action {
    Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/audit" -Token $operatorToken
}

# ============================================================
# 6. ESCALADA DE PRIVILEGIOS (API)
# ============================================================

Write-Host "`n=== 6. Escalada de privilegios ===" -ForegroundColor Cyan

$me = $null
$clientUser = $null
$roles = $null

try {
    $me = Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/auth/me" -Token $adminToken
    Write-Pass 'Admin consulta su perfil'
} catch {
    Write-Fail 'Admin consulta su perfil' $_.Exception.Message
}

try {
    $users = Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/users?page=1&limit=100" -Token $adminToken
    $clientUser = $users.data | Where-Object { $_.username -eq 'mgomez' } | Select-Object -First 1
    Write-Pass 'Admin lista usuarios'
} catch {
    Write-Fail 'Admin lista usuarios' $_.Exception.Message
}

try {
    $rolesResponse = Invoke-Api -Method Get -Url "$BaseUrlUsers/api/v1/roles?page=1&limit=100" -Token $adminToken
    $roles = $rolesResponse.data
    Write-Pass 'Admin lista roles'
} catch {
    Write-Fail 'Admin lista roles' $_.Exception.Message
}

if ($me -and $roles) {
    $clientRole = $roles | Where-Object { $_.rol -eq 'CLIENTE' } | Select-Object -First 1
    $adminRole = $roles | Where-Object { $_.rol -eq 'ADMIN' } | Select-Object -First 1

    if ($clientRole) {
        Test-HttpStatus -Name 'Admin NO puede auto-asignarse CLIENTE (403)' -ExpectedStatus 403 -Action {
            Invoke-Api -Method Post -Url "$BaseUrlUsers/api/v1/user-roles" -Token $adminToken -Body @{
                userId = $me.userId
                roleId = $clientRole.id
            }
        }
    }

    if ($clientUser -and $adminRole) {
        Test-HttpStatus -Name 'Admin NO puede promover un cliente a ADMIN (403)' -ExpectedStatus 403 -Action {
            Invoke-Api -Method Post -Url "$BaseUrlUsers/api/v1/user-roles" -Token $adminToken -Body @{
                userId = $clientUser.id
                roleId = $adminRole.id
            }
        }
    }
}

# ============================================================
# 7. CORREO FALSO
# ============================================================

Write-Host "`n=== 7. Registro con correo falso ===" -ForegroundColor Cyan

$randomSuffix = Get-Random -Minimum 100000 -Maximum 999999
Test-HttpStatus -Name 'Registro con example.com rechazado (400)' -ExpectedStatus 400 -Action {
    Invoke-Api -Method Post -Url "$BaseUrlUsers/api/v1/auth/register" -Body @{
        cedula          = "9$randomSuffix" + '000'
        nombres         = 'Correo'
        apellidos       = 'Falso'
        fechaNacimiento = '1995-01-15'
        email           = "atacante$randomSuffix@example.com"
        telefono        = "09$randomSuffix" + '00'
        password        = 'ClaveSegura2026!'
    }
}

# ============================================================
# 8. DEFENSA EN PROFUNDIDAD (PostgreSQL)
# ============================================================

if (-not $SkipDb) {
    Write-Host "`n=== 8. Defensa en profundidad: PostgreSQL ===" -ForegroundColor Cyan

    if ($order) {
        Test-DbReject -Name 'BD: total del pedido es inmutable' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "UPDATE orders SET total = 0.01 WHERE id = '$($order.id)';"

        Test-DbReject -Name 'BD: items de pedido aprobado son inmutables' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "UPDATE order_items SET unit_price = 0.01 WHERE order_id = '$($order.id)';"

        Test-DbReject -Name 'BD: auditoria de pedidos es append-only' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "DELETE FROM order_audit;"
    }

    if ($pendingOrder) {
        Test-DbReject -Name 'BD: cliente no puede autoaprobar su pedido' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "UPDATE orders SET status = 'APROBADA', decided_by = customer_id, decided_at = now() WHERE id = '$($pendingOrder.id)';"
    }

    Test-DbReject -Name 'BD: customer_role ADMIN prohibido' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "INSERT INTO orders (customer_id, customer_email, customer_role, status, total, currency) VALUES (gen_random_uuid(), 'admin@correo.com', 'ADMIN', 'PENDIENTE', 10.00, 'USD');"

    Test-DbReject -Name 'BD: total negativo prohibido' -Service 'orders-db' -Database 'order_db' -User 'order_user' -Sql "INSERT INTO orders (customer_id, customer_email, customer_role, status, total, currency) VALUES (gen_random_uuid(), 'cliente@correo.com', 'CLIENTE', 'PENDIENTE', -5.00, 'USD');"

    Test-DbReject -Name 'BD: auditoria de usuarios es append-only' -Service 'users-db' -Database 'user_db' -User 'user_app' -Sql 'DELETE FROM audit_log;'

    Test-DbReject -Name 'BD: correo invalido rechazado por CHECK' -Service 'users-db' -Database 'user_db' -User 'user_app' -Sql "UPDATE users SET email = 'no-es-correo' WHERE username = 'jperez';"

    Test-DbReject -Name 'BD: ADMIN no puede adquirir rol CLIENTE' -Service 'users-db' -Database 'user_db' -User 'user_app' -Sql "UPDATE user_roles SET role_id = (SELECT id FROM roles WHERE rol = 'CLIENTE') WHERE user_id = (SELECT id FROM users WHERE username = 'jperez') AND role_id = (SELECT id FROM roles WHERE rol = 'ADMIN');"
}

# ============================================================
# RESUMEN
# ============================================================

Write-Host "`n============================================" -ForegroundColor Cyan
if ($script:Failures.Count -eq 0) {
    Write-Host 'RESULTADO: TODAS LAS PRUEBAS PASARON' -ForegroundColor Green
    Write-Host '============================================' -ForegroundColor Cyan
    exit 0
}

Write-Host "RESULTADO: $($script:Failures.Count) PRUEBA(S) FALLARON" -ForegroundColor Red
foreach ($failure in $script:Failures) {
    Write-Host " - $failure" -ForegroundColor Red
}
Write-Host '============================================' -ForegroundColor Cyan
exit 1
